# crystal: strict
require "../../spec_helper"

# Keep the declaration objects for retained methods. Each new table is built
# through ModuleType#add_def. The table below is independent of that code:
# C (Int32) precedes A (Int32 | String), B (Float64) compares with neither.
private class MethodOrderWalk
  private record Version, key : UInt8, declaration : Crystal::Def, edited : Bool = false

  private alias Layout = Array(Version)

  private RESTRICTIONS = {"Int32 | String", "Float64", "Int32", "Bool", "String"}
  private LABELS       = {"A", "B", "C", "D", "E"}
  private HAND_ORDER   = {
    "" => "",
    "A" => "A", "B" => "B", "C" => "C",
    "AB" => "AB", "BA" => "BA", "AC" => "CA",
    "CA" => "CA", "BC" => "BC", "CB" => "CB",
    "ABC" => "CAB", "ACB" => "CAB", "BAC" => "BCA",
    "BCA" => "BCA", "CAB" => "CAB", "CBA" => "CBA",
  }

  @list_of_templates = [] of Crystal::Def
  @owner : Crystal::ModuleType
  @reader : Crystal::Type
  getter layouts = 0_u8
  getter changes = 0_u16
  getter pairs = 0_u16
  getter reuses_by_event = Hash(Symbol, UInt16).new(0_u16)
  getter restorations = 0_u16

  def initialize(@limit : UInt8, @interleaved : Bool, preview : Bool)
    flags = preview ? "preview_overload_order" : ""
    source = "class OrderOwner\nend\nclass OrderReader < OrderOwner\n  def own; end\nend"
    program = semantic(source, filename: "order.cr", flags: flags).program
    @reader = program.types["OrderReader"]
    @owner = program.types["OrderOwner"].as?(Crystal::ModuleType) || fail "expected a class"
    @limit.times do |key|
      restriction = RESTRICTIONS[key]
      name = @interleaved && key == 1_u8 ? "b" : "a"
      declaration = parse("def #{name}(value : #{restriction}); end").as?(Crystal::Def) || fail "expected a method"
      @list_of_templates << declaration
    end
  end

  # The empty root and each first declaration form independent spec cases.
  def check(first : UInt8?) : Nil
    list = [] of Version
    visit(list, false) unless first
    if first
      list << version(first)
      visit(list, true)
      list.pop
      fresh(list).should be_empty
    end
  end

  private def version(key : UInt8) : Version
    Version.new(key, @list_of_templates[key].clone)
  end

  private def visit(list : Layout, descend : Bool) : Nil
    @layouts += 1_u8
    check_overrides(list)
    saved = fresh(list)
    check_changes(list, saved, false)
    return unless descend
    @limit.times do |key|
      next if list.any? { |entry| entry.key == key }
      list << version(key)
      visit(list, true)
      list.pop
      compare_order(saved, fresh(list), :backtrack)
    end
  end

  # Use copies for actual overrides. The links belong only to this pass.
  private def check_overrides(list : Layout) : Nil
    @owner.defs.try &.clear
    originals = list.map do |entry|
      original = entry.declaration.clone
      fail "unexpected replacement" if @owner.add_def(original)
      original
    end
    originals.each do |original|
      replacement = original.clone
      fail "premature link" if original.next || replacement.previous
      replaced = @owner.add_def(replacement)
      fail "wrong replacement" unless replaced.try(&.same?(original))
      fail "missing previous" unless replacement.previous.try(&.def.same?(original))
      fail "missing next" unless original.next.try(&.same?(replacement))
    end
  end

  private def fresh(list : Layout) : Array(Crystal::Def)
    @owner.defs.try &.clear
    list.each_with_index do |entry, index|
      entry.declaration.body = entry.edited ? Crystal::StringLiteral.new("edited") : Crystal::Nop.new
      entry.declaration.location = Crystal::Location.new("order.cr", (index.to_u8 + 2_u8).to_i32, 3_u8.to_i32)
      fail "duplicate signature" if @owner.add_def(entry.declaration)
    end
    result = [] of Crystal::Def
    @owner.defs.try &.each_value do |group|
      group.each { |entry| result << entry.def }
    end
    if @limit == 3_u8 && list.all? { |entry| entry.declaration.name == "a" }
      input = list.map { |entry| LABELS[entry.key] }.join
      actual = result.map do |a_def|
        source = list.find { |entry| entry.declaration.same?(a_def) } || fail "unrecognized definition"
        LABELS[source.key]
      end.join
      fail "hand order #{input} expected #{HAND_ORDER[input]}, got #{actual}" unless HAND_ORDER[input] == actual
    end
    result
  end

  private def check_changes(list : Layout, saved : Array(Crystal::Def), second : Bool) : Nil
    each_change(list) do |event, changed|
      if second
        @pairs += 1_u16
      else
        @changes += 1_u16
      end
      next_saved = replay(list, changed, saved, event)
      check_changes(changed, next_saved, true) if !second && @limit == 3_u8
      restored = replay(changed, list, next_saved, :undo)
      compare_order(saved, restored, :undo)
      @restorations += 1_u16
    end
  end

  private def replay(before : Layout, after : Layout, saved : Array(Crystal::Def), event : Symbol) : Array(Crystal::Def)
    removed = difference(before, after)
    added = difference(after, before)
    inherited = all_methods
    had_method = @reader.has_def?("a")
    expected = fresh(after)
    snapshot = saved.dup
    read = Crystal::InferReuse::MethodListRead.new(@owner, "methods", saved, nil, false)
    replay = Crystal::InferReuse::MethodListReplay.new([read], added, removed)
    fail "read already consumed" if replay.complete?
    result = begin
      actual = replay.methods(@owner, "methods")
      compare_order(expected, actual, event)
      @reuses_by_event[event] += 1_u16
      actual
    rescue ex : Crystal::InferReuse::Refusal
      raise ex unless ex.message == "cannot prove the declaration order of methods for OrderOwner"
      expected
    end
    fail "missing read" unless replay.complete?
    compare_order(snapshot, read.list_of_defs, :saved)
    check_reader(inherited, had_method, added, removed, event)
    result
  end

  private def all_methods : Array(Crystal::Def)
    Crystal::TypeNode.all_methods(@reader).elements.map do |node|
      node.as?(Crystal::Def) || fail "expected a method"
    end
  end

  # Exercise both ancestor reads at every edge. The clean table already
  # contains the edited parent. The child starts with an unrelated method.
  private def check_reader(inherited : Array(Crystal::Def), had_method : Bool, added : Array(Crystal::Def), removed : Array(Crystal::Def), event : Symbol) : Nil
    read = Crystal::InferReuse::MethodListRead.new(@reader, "all_methods", inherited, nil, false)
    replay = Crystal::InferReuse::MethodListReplay.new([read], added, removed)
    snapshot = inherited.dup
    fail "inherited read consumed" if replay.complete?
    begin
      actual = replay.methods(@reader, "all_methods")
      compare_order(all_methods, actual, event)
    rescue ex : Crystal::InferReuse::Refusal
      raise ex unless ex.message == "cannot prove the declaration order of methods for OrderOwner" ||
                      ex.message == "cannot prove the declaration order of methods for OrderReader"
    end
    fail "missing inherited read" unless replay.complete?
    compare_order(snapshot, read.list_of_defs, :saved)

    question = Crystal::InferReuse::MethodListRead.new(@reader, "has_method?", [] of Crystal::Def, "a", had_method)
    query = Crystal::InferReuse::MethodListReplay.new([question], added, removed)
    fail "query consumed" if query.complete?
    begin
      answer = query.has_method?(@reader, "a")
      fail "stale answer after #{event}" unless answer == @reader.has_def?("a")
      fail "wrong retained answer" unless query.edited(question).answer == answer
    rescue ex : Crystal::InferReuse::Refusal
      raise ex unless ex.message == "a macro asked OrderReader.has_method?(a) of a removed method"
    end
    fail "missing query" unless query.complete?
    fail "saved answer changed" unless question.answer == had_method
  end

  private def difference(left : Layout, right : Layout) : Array(Crystal::Def)
    left.reject { |entry| right.any? { |other| entry.declaration.same?(other.declaration) } }.map(&.declaration)
  end

  private def compare_order(expected : Array(Crystal::Def), actual : Array(Crystal::Def), event : Symbol) : Nil
    fail "wrong size after #{event}" unless expected.size == actual.size
    expected.each_with_index do |declaration, index|
      unless declaration.same?(actual[index])
        fail "stale after #{event} at #{index}: expected #{declaration}, got #{actual[index]}"
      end
    end
  end

  # The longest path holds five declarations. Each edge changes one small
  # layout. Return to its parent before examining the next edge.
  private def each_change(list : Layout, &test : Symbol, Layout -> Nil) : Nil
    size = list.size.to_u8
    @limit.times do |key|
      next if list.any? { |entry| entry.key == key }
      (size + 1_u8).times do |index|
        changed = list.dup
        changed.insert(index, version(key))
        test.call(:add, changed)
        if index < size
          changed = list.dup
          changed[index] = version(key)
          test.call(:replace, changed)
        end
      end
    end
    size.times do |index|
      changed = list.dup
      changed.delete_at(index)
      test.call(:remove, changed)

      changed = list.dup
      entry = list[index]
      changed[index] = Version.new(entry.key, entry.declaration, !entry.edited)
      test.call(:body, changed)

      changed = list.dup
      changed[index] = Version.new(entry.key, entry.declaration.clone, entry.edited)
      test.call(:replace, changed)

      changed = list.dup
      renamed = entry.declaration.clone
      renamed.name = renamed.name == "renamed" ? @list_of_templates[entry.key].name : "renamed"
      changed[index] = Version.new(entry.key, renamed, entry.edited)
      test.call(:rename, changed)

      size.times do |other|
        if index < other
          changed = list.dup
          changed[index] = Version.new(list[other].key, list[other].declaration.clone, list[other].edited)
          changed[other] = Version.new(entry.key, entry.declaration.clone, entry.edited)
          test.call(:reorder, changed)
        end
        next if index == other
        changed = list.dup
        changed.delete_at(index)
        changed.insert(other, Version.new(entry.key, entry.declaration.clone, entry.edited))
        test.call(:move, changed)
      end
    end
  end
end

describe Crystal::InferReuse::MethodListReplay do
  describe "ordered subsets" do
    {false, true}.each do |preview|
      {false, true}.each do |interleaved|
        {3_u8, 5_u8}.each do |limit|
          (limit + 1_u8).times do |branch|
            it "walks #{limit} restrictions branch #{branch}, interleaved #{interleaved}, preview #{preview}" do
              walk = MethodOrderWalk.new(limit, interleaved, preview)
              walk.check(branch.zero? ? nil : branch - 1_u8)
              if limit == 3_u8
                walk.layouts.should eq(branch.zero? ? 1_u8 : 5_u8)
                walk.changes.should eq(branch.zero? ? 3_u16 : 84_u16)
                walk.pairs.should eq(branch.zero? ? 30_u16 : 1487_u16)
              else
                walk.layouts.should eq(branch.zero? ? 1_u8 : 65_u8)
                walk.changes.should eq(branch.zero? ? 5_u16 : 2772_u16)
                walk.pairs.should eq(0_u16)
              end
              walk.reuses_by_event[:body].should be > 0_u16 unless branch.zero?
              # Separate names allow successful reorders, even with just
              # two versions. A fallback for every edit would hide faults.
              if interleaved && !branch.zero?
                {:add, :remove, :replace, :reorder, :rename, :move, :body, :undo}.each do |event|
                  walk.reuses_by_event[event].should be > 0_u16
                end
              end
              walk.restorations.should eq(walk.changes + walk.pairs)
            end
          end
        end
      end
    end
  end
end
