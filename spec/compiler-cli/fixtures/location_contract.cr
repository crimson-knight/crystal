require "spec"
require "compiler/crystal/syntax"

# The enclosing CLI spec appends the same extension that a library can add
# after this require. A type query here must already see the chosen form.
{% if Crystal::Location.class? %}
  class Crystal::Location
    # Returns the fields read by extensions written for the original class.
    def extension_fields : {String | VirtualFile | Nil, Int32, Int32}
      {@filename, @line_number, @column_number}
    end
  end
{% end %}

alias Position = Crystal::Location

describe Crystal::Location do
  it "preserves each coordinate across the packed limits and AST reads" do
    Position.from_bits?(0_u64).should be_nil
    Position.bits(nil).should eq(0_u64)
    node = Crystal::Nop.new
    node.location.should be_nil
    {
      {nil, 0, 0, 0_u64},
      {"", 1, 1, 0_u64},
      {"a", 4_194_303, 65_535, 0_u64},
      {"a", 4_194_304, 65_535, 1_u64},
      {"a", 4_194_303, 65_536, 1_u64},
      {"a", -1, 0, 1_u64},
      {"b", Int32::MIN, Int32::MAX, 1_u64},
      {"b", Int32::MAX, Int32::MIN, 1_u64},
      {"a", 2, 3, 0_u64},
    }.each do |file, line, column, overflow|
      point = Position.new(file, line, column)
      (point.bits >> 63).should eq(overflow)
      node.at(point)
      restored = node.location.should_not(be_nil)
      {point, restored}.each do |location|
        {location.filename, location.line_number, location.column_number}.should eq({file, line, column})
        {% if Crystal::Location.class? %}
          location.extension_fields.should eq({file, line, column})
        {% else %}
          sizeof(Position).should eq(8)
        {% end %}
        location.to_s.should eq("#{file}:#{line}:#{column}")
        location.inspect.should eq(location.to_s)
        same = Position.new(file, line, column)
        location.should eq(same)
        location.hash.should eq(same.hash)
      end
    end
    node.location = nil
    node.location.should be_nil
  end

  it "orders only locations in the same physical file" do
    point = Position.parse("a:1:2")
    (point <=> Position.new("a", 1, 1)).should eq(1)
    (point <=> Position.new("a", 1, 2)).should eq(0)
    (point <=> Position.new("a", 2, 1)).should eq(-1)
    (point <=> Position.new("b", 1, 2)).should be_nil
    point.should_not eq(Position.new("b", 1, 2))
    Position.parse("a:1:1").should eq(Position.new("a", 1, 1))
    Position.parse("a:2147483647:2147483647").should eq(Position.new("a", Int32::MAX, Int32::MAX))
    expect_raises(ArgumentError, "cursor location must be file:line:column") { Position.parse("a::1") }
    expect_raises(ArgumentError, "cursor location must be file:line:column") { Position.parse("a:1") }
    expect_raises(ArgumentError, "line must be a positive integer, not 0") { Position.parse("a:0:1") }
    expect_raises(ArgumentError, "column must be a positive integer, not 0") { Position.parse("a:1:0") }
    expect_raises(ArgumentError, "line must be a positive integer, not 2147483648") { Position.parse("a:2147483648:1") }
    expect_raises(ArgumentError, "column must be a positive integer, not 2147483648") { Position.parse("a:1:2147483648") }
  end

  it "distinguishes a nested macro definition from its expansion" do
    definition = Position.new("definition.cr", 2, 1)
    expansion = Position.new("caller.cr", 3, 4)
    outer = Crystal::Macro.new("outer")
    outer.location = definition
    parent = Crystal::VirtualFile.new(outer, "", expansion)
    inner = Crystal::Macro.new("inner")
    inner.location = Position.new(parent, 5, 6)
    child = Crystal::VirtualFile.new(inner, "", Position.new(parent, 7, 8))
    point = Position.new(child, 9, 10)
    restored = Crystal::Nop.new.at(point).location.should_not(be_nil)
    restored.macro_location.should eq(definition)
    restored.expanded_location.should eq(expansion)
    restored.original_filename.should eq("caller.cr")
    (point <=> restored).should be_nil
    empty = Position.new(nil, 0, 0)
    empty.macro_location.should be_nil
    empty.expanded_location.should be_nil
    {% if Crystal::Location.class? %}
      restored.extension_fields.should eq({child, 9, 10})
    {% end %}
  end

  it "keeps the filename and its index together across two native workers" do
    list_of_paths = [{"alpha.cr", "beta.cr"}, {"green.cr", "orange.cr"}]
    # Register both pairs first. A lookup can race even when the tables
    # have stopped growing and the four strings stay alive.
    list_of_paths.each do |left, right|
      Position.new(left, 3, 5).filename.should eq(left)
      Position.new(right, 3, 5).filename.should eq(right)
    end
    ready = Atomic(UInt8).new(0_u8)
    mismatches = Atomic(UInt32).new(0_u32)
    list_of_threads = list_of_paths.map do |left, right|
      Thread.new do
        wrong = 0_u32
        ready.add(1_u8)
        until ready.get == 2_u8
          Thread.yield
        end
        100_000_u32.times do |index|
          path = index.even? ? left : right
          first = Position.new(path, 3, 5)
          last = Position.new(path, 4, 7)
          wrong += 1 unless first.filename == path && last.filename == path && first < last
        end
        mismatches.add(wrong)
      end
    end
    list_of_threads.each(&.join)
    mismatches.get.should eq(0_u32)
  end

  it "checks literals and dynamic patterns in the same dialect" do
    /ab/.matches?("ab").should be_true
    Regex.new("ab").matches?("ac").should be_false
    {% if Crystal::Location.class? %}
      {
        {/a(?=b)/, "ab", "ac"},
        {/(?<=a)b/, "ab", "cb"},
        {/(a)\1/, "aa", "ab"},
        {/skip(*SKIP)(*FAIL)|ip/, "ip", "skip"},
      }.each do |pattern, accepted, refused|
        {pattern, Regex.new(pattern.source)}.each do |expression|
          expression.matches?(accepted).should be_true
          expression.matches?(refused).should be_false
        end
      end
    {% end %}
  end
end

puts {{ Crystal::Location.class? }}, {{ Regex::Engine.resolve.name.stringify }}
