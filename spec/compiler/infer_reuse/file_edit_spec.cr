require "../../spec_helper"

private OLD_TEXT = <<-CRYSTAL
  # A comment
  class Greeter
    def greet(name : String) : String
      "Hello \#{name}"
    end

    private def shout(name : String) : String
      greet(name).upcase
    end
  end

  def top_level : Int32
    1
  end

  macro made
    def made_value : Int32
      1
    end
  end

  puts Greeter.new.greet("x")

  CRYSTAL

private def compare(new_text : String, old_text = OLD_TEXT) : Crystal::InferReuse::FileEdit
  Crystal::InferReuse::FileEdit.compare(Crystal::Program.new, "greeter.cr", old_text, new_text)
end

private def refusal_of(new_text : String, old_text = OLD_TEXT) : String
  compare(new_text, old_text)
  fail "expected a refusal"
rescue ex : Crystal::InferReuse::Refusal
  ex.message.not_nil!
end

describe Crystal::InferReuse::FileEdit do
  it "finds the method whose body changed" do
    edit = compare(OLD_TEXT.sub("Hello", "Hi"))
    edit.list_of_changed_defs.map(&.new_def.name).should eq(["greet"])
    edit.list_of_changed_defs.first.old_line.should eq(3)
    edit.line_shift.identity?.should be_true
    edit.bodies_only?.should be_true
  end

  it "finds private and top-level methods" do
    edit = compare(OLD_TEXT.sub(".upcase", ".downcase").sub("  1\nend", "  2\nend"))
    edit.list_of_changed_defs.map(&.new_def.name).sort!.should eq(["shout", "top_level"])
    edit.bodies_only?.should be_true
  end

  it "finds nothing in an unchanged text" do
    edit = compare(OLD_TEXT)
    edit.list_of_changed_defs.should be_empty
    edit.bodies_only?.should be_true
  end

  it "moves the lines after a body that grew" do
    edit = compare(OLD_TEXT.sub("    \"Hello", "    1\n    2\n    3\n    \"Hello"))
    edit.list_of_changed_defs.map(&.new_def.name).should eq(["greet"])
    shift = edit.line_shift
    shift.apply(2).should eq(2)   # class Greeter
    shift.apply(5).should eq(8)   # the `end` of greet
    shift.apply(7).should eq(10)  # private def shout
    shift.apply(8).should eq(11)  # its unchanged body
    shift.apply(22).should eq(25) # puts ...
    edit.replaced_line?(4).should be_true
    edit.replaced_line?(8).should be_false
  end

  it "moves the lines after a body that shrank" do
    grown = OLD_TEXT.sub("    \"Hello", "    1\n    2\n    \"Hello")
    edit = compare(OLD_TEXT, grown)
    edit.line_shift.apply(10).should eq(8)
  end

  it "finds an added method and moves the lines after it" do
    edit = compare(OLD_TEXT.sub("  end\n\n  private def shout", "  end\n\n  # Says it twice.\n  def twice(name : String) : String\n    greet(name) * 2\n  end\n\n  private def shout"))
    edit.list_of_added_defs.map(&.new_def.name).should eq(["twice"])
    edit.list_of_added_defs.first.list_of_scopes.size.should eq(1)
    edit.list_of_changed_defs.should be_empty
    edit.line_shift.apply(7).should eq(12)
    edit.line_shift.apply(3).should eq(3)
  end

  it "finds a removed method" do
    edit = compare(OLD_TEXT.sub("\n  private def shout(name : String) : String\n    greet(name).upcase\n  end\n", ""))
    edit.list_of_removed_defs.map(&.old_def.name).should eq(["shout"])
    edit.list_of_removed_defs.first.old_first_line.should eq(7)
    edit.replaced_line?(8).should be_true
    edit.line_shift.apply(12).should eq(8)
  end

  it "refuses statements before an added or removed method" do
    plain = "class Sample\nend\n"
    shared = "class Sample\n  puts 7; def spare\n  end\nend\n"
    message = "greeter.cr:2 has code before method 'spare'"
    refusal_of(shared, plain).should eq(message)
    refusal_of(plain, shared).should eq(message)
  end

  it "refuses a statement after the end of an empty method in either direction" do
    plain = "class Sample\nend\n"
    shared = "class Sample\n  def spare\n  end; puts 7\nend\n"
    message = "greeter.cr:3 has code after method 'spare'"
    refusal_of(shared, plain).should eq(message)
    refusal_of(plain, shared).should eq(message)
  end

  it "checks both ends of a one-line method in character columns" do
    plain = "class Sample\nend\n"
    method = "class Sample\n  def spare; \"🌲\"; end\nend\n"
    compare(method, plain).list_of_added_defs.first.new_def.name.should eq("spare")
    compare(plain, method).list_of_removed_defs.first.old_def.name.should eq("spare")
    shared = method.sub("; end", "; end; puts 7")
    message = "greeter.cr:2 has code after method 'spare'"
    refusal_of(shared, plain).should eq(message)
    refusal_of(plain, shared).should eq(message)
  end

  it "allows whitespace and a trailing comment but checks code before the comment" do
    plain = "class Sample\nend\n"
    commented = "class Sample\n\tdef spare\n\t  1\n\tend  # note\nend\n"
    added = compare(commented, plain)
    added.list_of_added_defs.first.new_def.name.should eq("spare")
    added.line_shift.apply(2).should eq(5)
    removed = compare(plain, commented)
    removed.list_of_removed_defs.first.old_def.name.should eq("spare")
    removed.line_shift.apply(5).should eq(2)
    shared = commented.sub("end  #", "end; puts 7 #")
    refusal_of(shared, plain).should eq("greeter.cr:4 has code after method 'spare'")
    refusal_of(plain, shared).should eq("greeter.cr:4 has code after method 'spare'")
    directive = commented.sub("# note", "#<loc:push>")
    refusal_of(directive, plain).should eq("greeter.cr:4 has code after method 'spare'")
    refusal_of(plain, directive).should eq("greeter.cr:4 has code after method 'spare'")
  end

  it "leaves new visibility modifiers to the top-level visitor" do
    plain = "class Sample\nend\n"
    {"private", "protected"}.each do |visibility|
      method = "class Sample\n  #{visibility} def spare\n  end\nend\n"
      refusal_of(method, plain).should eq("greeter.cr:2 has code before method 'spare'")
      compare(plain, method).list_of_removed_defs.first.old_def.name.should eq("spare")
    end
  end

  {
    {"statement after a literal", "# one\"; puts 7", "# one\"; puts 8"},
    {"literal content", "# one\"", "# two\""},
    {"literal below indentation", "  # one\" # tail\n  # Docs\n  #", "  # two\" # tail\n  # Docs\n  #"},
  }.each do |description, original, edited|
    it "checks #{description} above a changed method header in both directions" do
      before = "class Sample\n  puts \"a\n#{original}\n  def spare(x : Int32); end\nend\n"
      header = before.sub("Int32", "Int64")
      compare(header, before).list_of_added_defs.first.new_def.name.should eq("spare")
      after = header.sub(original, edited)
      message = "greeter.cr:3 changed outside a method body"
      refusal_of(after, before).should eq(message)
      refusal_of(before, after).should eq(message)
    end
  end

  {
    {"quoted symbol", "  puts :\"a\n    # one\"\n"},
    {"plain closing text", "  puts :\"a\n    one\"\n"},
    {"percent literal", "  puts %(a\n    # one)\n"},
    {"heredoc", "  puts <<-TXT\n    # one\n    TXT\n"},
    {"regular expression", "  puts /a\n    # one/x.source\n"},
    {"string array", "  puts %w(a\n    # one).last\n"},
  }.each do |description, literal|
    it "keeps the last line of a multiline #{description} outside the next method" do
      before = "class Runner\n#{literal}  def spare(x : Int32) : Int32\n    1\n  end\nend\n"
      changed = before.sub("one", "two")
      {changed, changed.sub("x : Int32", "x : Int64")}.each do |after|
        { {before, after}, {after, before} }.each do |original, edited|
          refusal = expect_raises(Crystal::InferReuse::Refusal) do
            Crystal::InferReuse::FileEdit.compare(Crystal::Program.new, "main.cr", original, edited)
          end
          refusal.message.should eq("main.cr:3 changed outside a method body")
        end
      end
    end
  end

  it "finds the body edit below an unchanged multiline quoted symbol" do
    before = "class Runner\n  puts :\"a\n    # one\"\n  def other : Int32\n    1\n  end\nend\n"
    edit = compare(before.sub("    1", "    2"), before)
    edit.bodies_only?.should be_true
    edit.list_of_changed_defs.size.should eq(1_u8)
    edit.list_of_changed_defs.first.old_line.should eq(4_u8)
  end

  it "moves only the documentation belonging to the method" do
    plain = "class Sample\n  def other; end\nend\n"
    documented = plain.sub("  def other", "  # First\n  #\n  # Last\n  def spare; end\n  def other")
    edit = compare(documented, plain)
    edit.list_of_added_defs.first.new_def.doc.should be_nil
    edit.line_shift.apply(2).should eq(6)
    removed = compare(plain, documented)
    removed.list_of_removed_defs.first.old_def.doc.should be_nil
    removed.line_shift.apply(6).should eq(2)
    program = Crystal::Program.new
    program.wants_doc = true
    requested = Crystal::InferReuse::FileEdit.compare(program, "greeter.cr", plain, documented)
    requested.list_of_added_defs.first.new_def.doc.should eq("First\n\nLast")
    code = documented.sub("# First", "puts 7")
    refusal_of(code, plain).should eq("greeter.cr:2 changed outside a method body")
    refusal_of(plain, code).should eq("greeter.cr:2 changed outside a method body")
  end

  it "recognizes a single bare comment even at the start of the file" do
    added = "#\ndef spare; end\n"
    compare(added, "").list_of_added_defs.first.new_def.name.should eq("spare")
    compare("", added).list_of_removed_defs.first.old_def.name.should eq("spare")
    compare(added.gsub("\n", "\r\n"), "").list_of_added_defs.first.new_def.name.should eq("spare")
  end

  it "reads a changed method header as a method removed and one added" do
    edit = compare(OLD_TEXT.sub("def greet(name : String) : String", "def greet(name : String) : String?"))
    edit.list_of_removed_defs.map(&.old_def.name).should eq(["greet"])
    edit.list_of_added_defs.map(&.new_def.name).should eq(["greet"])
    edit.list_of_changed_defs.should be_empty
  end

  it "refuses a change outside every method" do
    refusal_of(OLD_TEXT.sub("# A comment", "# Another comment")).should contain("greeter.cr:1 changed outside a method body")
    refusal_of(OLD_TEXT.sub(%(greet("x")), %(greet("y")))).should contain("outside a method body")
    refusal_of(OLD_TEXT.sub("class Greeter\n", "class Greeter\n  @x = 1\n")).should contain("outside a method body")
  end

  it "refuses a change inside a macro" do
    refusal_of(OLD_TEXT.sub("    1\n  end\nend", "    2\n  end\nend")).should contain("outside a method body")
  end

  it "refuses an annotation added with a method" do
    refusal_of(OLD_TEXT.sub("class Greeter\n", "class Greeter\n  @[AlwaysInline]\n  def other\n  end\n")).should contain("outside a method body")
  end

  it "refuses moving a line that uses __LINE__" do
    with_line = OLD_TEXT.sub(%(puts Greeter.new.greet("x")), %(puts __LINE__))
    refusal_of(with_line.sub("    \"Hello", "    1\n    \"Hello"), with_line).should contain("uses __LINE__")
  end
end

describe Crystal::Location::LineShift do
  it "applies steps and composes" do
    first = Crystal::Location::LineShift.new([{1, 0}, {10, 3}])
    second = Crystal::Location::LineShift.new([{1, 0}, {5, -1}, {20, 2}])
    first.apply(9).should eq(9)
    first.apply(10).should eq(13)
    both = first.then(second)
    (1..40).each do |line|
      both.apply(line).should eq(second.apply(first.apply(line)))
    end
  end
end
