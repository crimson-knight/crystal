require "../../spec_helper"

private THREAD_LOCAL_WITHOUT_WRITE = "@[ThreadLocal] must precede a statement that writes a class variable, outside of any block or proc in it: put it directly on the class variable write"

# Finds the list that starts with an annotation.
private class AnnotatedListFinder < Visitor
  getter list : Expressions?

  def visit(node : Expressions) : Bool
    @list = node if node.expressions.first?.is_a?(Annotation)
    true
  end

  def visit(node : ASTNode) : Bool
    true
  end
end

describe "Normalize: expressions" do
  it "normalizes an empty expression with begin/end" do
    assert_normalize "begin\nend", "begin\nend"
  end

  it "normalizes an expression" do
    assert_normalize "(1 < 2).as(Bool)", "(1 < 2).as(Bool)"
  end

  it "normalizes expressions with begin/end" do
    assert_normalize "begin\n  1\n  2\nend", "begin\n  1\n  2\nend"
  end

  describe "a list of statements in a method" do
    it "becomes part of the list around it" do
      a_def = Parser.parse("def foo\n  1\n  begin\n    2\n    3\n  end\nend")
      normalized = Program.new.normalize(a_def).as(Def).body.as(Expressions)
      normalized.expressions.map(&.class).should eq([NumberLiteral, NumberLiteral, NumberLiteral])
    end

    it "merges the group after an annotation even across empty statements" do
      ["", "()\n  ", "{% if false %}\n  {% end %}\n  "].each do |nothing|
        body = Parser.parse("def foo\n  @[Tag]\n  #{nothing}begin\n    2\n    3\n  end\nend")
        normalized = Program.new.normalize(body).as(Def).body.as(Expressions)
        normalized.expressions.any?(Expressions).should be_false
        normalized.expressions.last.should be_a(NumberLiteral)
      end
    end
  end

  # A list outside of a method can belong to a block that turns into a proc, or
  # be the output of a macro, so what it belongs to makes no difference.
  it "marks every member of a written or lowered group wherever it stands" do
    {
      "%s",
      "class Foo\n%s\nend",
      "fun foo\n%s\nend",
      "->{\n%s\n}",
      "foo do\n%s\nend",
      "FOO = begin\n%s\nend",
      "FOO : Int32 = begin\n%s\nend",
      "@@foo : Int32 = begin\n%s\nend",
    }.each do |code|
      {"begin\n  2\n  3\nend", "(2; 3)", "foo[0] += 1"}.each do |group|
        finder = AnnotatedListFinder.new
        Program.new.normalize(Parser.parse(code.sub("%s", "@[Tag]\n#{group}"))).accept finder
        list = finder.list.should_not be_nil
        list.expressions.any?(Expressions).should be_false
        list.statement_group(list[0]).should be_nil
        mark = list.statement_group(list[1]).should_not be_nil
        list.expressions.each_with_index do |statement, index|
          list.statement_group(statement).should be(mark) unless index == 0
        end
      end
    end
  end

  it "merges a source given to the compiler after one that ends with an annotation or a macro call" do
    {"@[Tag]", "foo"}.each do |last_statement|
      sources = ["1\n#{last_statement}", "2\n3"].map { |source| Parser.parse(source).as(ASTNode) }
      normalized = Program.new.normalize(Expressions.new(sources)).as(Expressions)
      normalized.expressions.size.should eq(4)
      normalized.@statement_groups.should be_nil
      normalized.expressions.any?(Expressions).should be_false
    end
  end

  it "preserves nested boundaries and separates adjacent identical groups through cloning" do
    list = Program.new.normalize(Parser.parse("1; (1; (1; 1)); (1; 1); 1")).should be_a(Expressions)
    {list, list.clone}.each do |body|
      body.expressions.size.should eq(7)
      body.statement_group(body[0]).should be_nil
      outer = body.statement_group(body[1]).should_not be_nil
      outer.parent.should be_nil
      inner = body.statement_group(body[2]).should_not be_nil
      inner.parent.should be(outer)
      body.statement_group(body[3]).should be(inner)
      following = body.statement_group(body[4]).should_not be_nil
      following.should_not be(outer)
      following.parent.should be_nil
      body.statement_group(body[5]).should be(following)
      body.statement_group(body[6]).should be_nil
    end
  end

  it "keeps group marks through a source list without grouping the source" do
    source = Parser.parse("1; (2; 3); 4")
    list = Program.new.normalize(Expressions.new([source] of ASTNode)).should be_a(Expressions)
    list.statement_group(list[0]).should be_nil
    group = list.statement_group(list[1]).should_not be_nil
    group.parent.should be_nil
    list.statement_group(list[2]).should be(group)
    list.statement_group(list[3]).should be_nil
  end
end

describe Crystal::Expressions do
  describe "#keyword=" do
    it "keeps plain lists at their original size and the keyword independent of the source flag" do
      instance_sizeof(Expressions).should eq(72)
      list = Program.new.normalize(Parser.parse("1; 2")).should be_a(Expressions)
      list.@statement_groups.should be_nil
      list.keyword.none?.should be_true
      list.holds_the_sources_given_to_the_compiler = true
      list.keyword = :begin
      list.holds_the_sources_given_to_the_compiler?.should be_true
      list.keyword.begin?.should be_true
      list.keyword = :paren
      list.holds_the_sources_given_to_the_compiler = false
      list.keyword.paren?.should be_true
      list.holds_the_sources_given_to_the_compiler?.should be_false
    end

    context "at the boundary of a parenthesized macro expansion" do
      it "keeps the annotation with a write inside the parentheses" do
        source = "class C; @@x = 0; macro mark; (1; @[ThreadLocal]; @@x = 1); end; def self.f; mark; end; end; C.f"
        semantic(source).program.types["C"].class_vars["@@x"].thread_local?.should be_true
      end
    end

    context "just past the boundary of the same expansion" do
      it "rejects the annotation before a write outside the parentheses" do
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) do
          semantic "class C; @@x = 0; macro mark; (1; @[ThreadLocal]); end; def self.f; mark; @@x = 1; end; end; C.f"
        end
      end
    end
  end

  describe "#clone_without_location" do
    it "keeps a plain copy free of group storage" do
      list = Program.new.normalize(Parser.parse("1; 2")).should be_a(Expressions)
      list.clone_without_location.@statement_groups.should be_nil
    end

    context "at the boundary between neighboring groups" do
      it "keeps the same two members together after a copy is nested" do
        original = Program.new.normalize(Parser.parse("begin; 1; (2; 3); end")).should be_a(Expressions)
        copy = original.clone_without_location
        list = Program.new.normalize(Expressions.new([copy, original.clone] of ASTNode)).should be_a(Expressions)
        first = list.statement_group(list[0]).should_not be_nil
        list.statement_group(list[1]).should_not(be_nil).parent.should be(first)
        list.statement_group(list[2]).should be(list.statement_group(list[1]))
        list.statement_group(list[3]).should_not be(first)
        original.statement_group(original[1]).should_not(be_nil).parent.should be_nil
      end
    end

    context "just past the boundary of the cloned group" do
      it "refuses to take a write from the next statement" do
        tree = Program.new.normalize(Parser.parse("class C; @@x = 0; def self.f; @[ThreadLocal]; (1; 2); @@x = 1; end; end; C.f"))
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) { semantic tree.clone }
      end
    end
  end
end

describe Crystal::Normalizer do
  describe "#transform" do
    it "merges a group after a call" do
      assert_normalize "foo; (1; 2)", "foo\n1\n2"
    end

    context "at the boundary of a nested group" do
      it "preserves the last write across a second normalization" do
        tree = Program.new.normalize(Parser.parse("class C; @@x = 0; def self.f; @[ThreadLocal]; ((1; 2); @@x = 1); end; end; C.f"))
        semantic(tree).program.types["C"].class_vars["@@x"].thread_local?.should be_true
      end
    end

    context "just past the boundary of a lowered statement" do
      it "refuses to take the write that follows the setter" do
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) do
          semantic "class C; @@x = 0; def count; nil; end; def count=(value); end; def self.f; @[ThreadLocal]; new.count ||= 1; @@x = 2; end; end; C.f"
        end
      end
    end
  end
end
