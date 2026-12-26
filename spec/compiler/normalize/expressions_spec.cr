require "../../spec_helper"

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

  it "keeps the list whole in a fun, a proc and a constant's value" do
    ["fun foo\n%s\nend", "->{\n%s\n}", "FOO = begin\n%s\nend"].each do |code|
      list = "  @[Tag]\n  begin\n    2\n    3\n  end"
      normalized = Program.new.normalize(Parser.parse(code % list))
      body = case normalized
             when FunDef      then normalized.body
             when ProcLiteral then normalized.def.body
             when Assign      then normalized.value
             end
      body.as(Expressions).expressions.map(&.class).should eq([Annotation, Expressions])
    end
  end

  it "makes a list outside of a method part of the list around it, after an annotation too" do
    normalized = Program.new.normalize(Parser.parse("@[Tag]\nbegin\n  1\n  2\nend")).as(Expressions)
    normalized.expressions.map(&.class).should eq([Annotation, NumberLiteral, NumberLiteral])
  end
end
