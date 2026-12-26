require "../../spec_helper"

# Finds the list that starts with an annotation.
private class AnnotatedListFinder < Visitor
  getter list_of_classes = [] of ASTNode.class

  def visit(node : Expressions) : Bool
    @list_of_classes = node.expressions.map { |exp| exp.class.as(ASTNode.class) } if node.expressions.first?.is_a?(Annotation)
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

    it "stays whole after an annotation" do
      ["", "()\n  ", "{% if false %}\n  {% end %}\n  "].each do |nothing|
        body = Parser.parse("def foo\n  @[Tag]\n  #{nothing}begin\n    2\n    3\n  end\nend")
        normalized = Program.new.normalize(body).as(Def).body.as(Expressions)
        normalized.expressions.last.should be_a(Expressions)
      end
    end
  end

  # A list outside of a method can belong to a block that turns into a proc, or
  # be the output of a macro, so what it belongs to makes no difference.
  it "keeps a list whole after an annotation wherever it stands" do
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
        finder.list_of_classes.should eq([Annotation, Expressions])
      end
    end
  end

  it "merges a source given to the compiler after one that ends with an annotation or a macro call" do
    {"@[Tag]", "foo"}.each do |last_statement|
      sources = ["1\n#{last_statement}", "2\n3"].map { |source| Parser.parse(source).as(ASTNode) }
      normalized = Program.new.normalize(Expressions.new(sources)).as(Expressions)
      normalized.expressions.size.should eq(4)
      normalized.expressions.any?(Expressions).should be_false
    end
  end
end
