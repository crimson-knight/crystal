# crystal: strict
require "../../spec_helper"

# Read the compiler's dispatch cases. A new operation on any of these
# receivers enters the comparison automatically, including shared methods.
private class ListingOperations < Crystal::Visitor
  RECEIVERS = {"Def", "ArrayLiteral", "TupleLiteral", "HashLiteral", "NamedTupleLiteral", "Expressions", "StringInterpolation"}

  getter entries = [] of Tuple(String, String)
  @owner = ""

  def visit(node : Crystal::ASTNode) : Bool
    case node
    when Crystal::ClassDef
      previous = @owner
      @owner = node.name.names.last
      node.body.accept self if @owner == "ASTNode" || RECEIVERS.includes?(@owner)
      @owner = previous
      false
    when Crystal::Def
      if node.name == "interpret_array_or_tuple_method"
        previous = @owner
        @owner = "Sequence"
        node.body.accept self
        @owner = previous
      elsif node.name == "interpret"
        node.body.accept self
      end
      false
    when Crystal::Case
      return true unless node.cond.as?(Crystal::Var).try(&.name) == "method"
      node.whens.each do |branch|
        branch.conds.each do |selector|
          method = selector.as(Crystal::StringLiteral).value
          RECEIVERS.each do |receiver|
            shared = @owner == "Sequence" && (receiver == "ArrayLiteral" || receiver == "TupleLiteral")
            @entries << {receiver, method} if shared || @owner == "ASTNode" || @owner == receiver
          end
        end
      end
      false
    else
      true
    end
  end
end

private class ListedLeaf < Crystal::Visitor
  getter last_number = ""

  def visit(node : Crystal::ASTNode) : Bool
    @last_number = node.value if node.is_a?(Crystal::NumberLiteral)
    true
  end
end

private class ListingTrial
  private alias Node = Crystal::ASTNode
  private alias Record = Crystal::InferReuse::SourceRecord

  @owner : Crystal::Type
  @program : Crystal::Program
  @reference : Crystal::Def

  def initialize(value : String)
    @program = compile(value)
    @owner = @program.types["Base"]
    @reference = compile("1_u8").types["Base"].lookup_defs("a").first
  end

  private def compile(value : String) : Crystal::Program
    semantic("annotation Tag; end\nclass Base\n  @[Tag]\n  def a : UInt8\n    #{value}\n  end\nend", filename: "listed.cr").program
  end

  # Fresh evaluation uses the original declarations. Recording and replay
  # both go through the production methods_for_macro entry point.
  def sample(receiver : String, method : String, record : Record?, replay : Bool) : Tuple(String, Bool)
    @program.infer_reuse_record = record
    @program.warnings = Crystal::WarningCollection.new
    if record
      if replay
        read = Crystal::InferReuse::MethodListRead.new(@owner, "methods", @owner.lookup_defs("a"), nil, false)
        record.method_list_replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [] of Crystal::Def)
      else
        rerun = Crystal::InferReuse::MacroRerun.new(@program, nil, nil, Crystal::Nop.new, @program, nil, nil, nil)
        record.method_list_frames.push(nil, false, rerun)
      end
    end
    list = Crystal::InferReuse.methods_for_macro(@program, @owner, "methods") { Crystal::TypeNode.methods(@owner) }
    node = container(receiver, list.elements.first.as(Crystal::Def))
    result = evaluate(receiver, node, method)
    return {result, false} unless record

    if replay
      record.method_list_replay.not_nil!.complete?.should be_true
    else
      record.method_list_frames.pop(result)
    end
    record.blocked_reason.should be_nil
    reads = record.list_of_def_body_reads
    unless reads.empty?
      reads.map(&.name).should eq(["a"])
      reads.first.filename.should eq("listed.cr")
    end
    {result, !reads.empty?}
  end

  private def container(receiver : String, declaration : Crystal::Def) : Node
    case receiver
    when "Def"                 then declaration
    when "ArrayLiteral"        then Crystal::ArrayLiteral.new([declaration] of Node)
    when "TupleLiteral"        then Crystal::TupleLiteral.new([declaration] of Node)
    when "HashLiteral"         then Crystal::HashLiteral.new([Crystal::HashLiteral::Entry.new(Crystal::SymbolLiteral.new("entry"), declaration)])
    when "NamedTupleLiteral"   then Crystal::NamedTupleLiteral.new([Crystal::NamedTupleLiteral::Entry.new("entry", declaration)])
    when "Expressions"         then Crystal::Expressions.new([declaration] of Node)
    when "StringInterpolation" then Crystal::StringInterpolation.new([declaration] of Node)
    else                            fail "unknown receiver #{receiver}"
    end
  end

  private def evaluate(receiver : String, node : Node, method : String) : String
    interpreter = Crystal::MacroInterpreter.new(@program, @program, @program, nil)
    interpreter.define_var("listed", node)
    args = [] of Node
    block = nil
    case method
    when "is_a?"
      return interpreter.accept(Crystal::IsA.new(Crystal::Var.new("listed"), Crystal::Path.new(receiver))).to_s
    when "nested"
      inner = Crystal::NamedTupleLiteral.new([Crystal::NamedTupleLiteral::Entry.new("entry", node)])
      return Crystal::ArrayLiteral.new([inner] of Node).stringify.to_s
    when "emit"
      interpreter.accept(Crystal::MacroExpression.new(Crystal::Var.new("listed")))
      return interpreter.to_s
    when "interpolate"
      literal = Crystal::StringInterpolation.new([Crystal::Var.new("listed")] of Node)
      return interpreter.accept(literal).to_s
    when "clone"
      return node.clone.to_s
    when "hash"
      return node.hash.to_s
    when "visit"
      visitor = ListedLeaf.new
      node.accept visitor
      return visitor.last_number
    when "==", "!="
      args << container(receiver, @reference)
    when "includes?", "push", "<<", "unshift"
      args << @reference
    when "annotation"
      args << Crystal::TypeNode.new(@program.types["Tag"])
    when "raise", "warning"
      args << Crystal::Var.new("listed")
    when "join"
      args << Crystal::StringLiteral.new("\n")
    when "+", "-"
      args << container(receiver, @reference)
    when "*"
      args << Crystal::NumberLiteral.new(2_u8)
    when "[]", "[]=", "has_key?"
      args << (receiver == "ArrayLiteral" || receiver == "TupleLiteral" ? Crystal::NumberLiteral.new(0_u8) : Crystal::SymbolLiteral.new("entry"))
      args << @reference if method == "[]="
    when "each", "each_with_index", "map", "map_with_index", "reject", "select", "sort_by", "any?", "all?", "reduce", "find"
      block = Crystal::Block.new([Crystal::Var.new("declaration")], Crystal::BoolLiteral.new(true))
    end
    answer = node.interpret(method, args, nil, block, interpreter, node.location)
    method == "warning" ? @program.warnings.infos.join("\n") : answer.to_s
  rescue ex : Crystal::MacroRaiseException
    raise ex unless method == "raise"
    ex.to_s
  end
end

describe Crystal::InferReuse do
  describe ".methods_for_macro" do
    it "covers the dispatch table before and after a body edit on recording and replay" do
      dispatch = ListingOperations.new
      parse(File.read(File.join(__DIR__, "../../../src/compiler/crystal/macros/methods.cr"))).accept dispatch
      entries = dispatch.entries
      entries.should contain({"Def", "body"})
      entries.should contain({"ArrayLiteral", "join"})
      entries.should contain({"TupleLiteral", "includes?"})
      entries.should contain({"HashLiteral", "double_splat"})
      entries.should contain({"NamedTupleLiteral", "values"})
      entries.should contain({"Expressions", "expressions"})
      entries.should contain({"StringInterpolation", "expressions"})
      ListingOperations::RECEIVERS.each do |receiver|
        {"emit", "interpolate", "clone", "hash", "visit", "is_a?", "nested"}.each do |action|
          entries << {receiver, action}
        end
      end
      entries.uniq.size.should eq(entries.size)
      before = ListingTrial.new("1_u8")
      after = ListingTrial.new("2_u8")
      missing = [] of String
      entries.each do |receiver, method|
        first = before.sample(receiver, method, nil, false).first
        second = after.sample(receiver, method, nil, false).first
        {false, true}.each do |replay|
          left, read_left = before.sample(receiver, method, Crystal::InferReuse::SourceRecord.new, replay)
          right, read_right = after.sample(receiver, method, Crystal::InferReuse::SourceRecord.new, replay)
          left.should eq(first)
          right.should eq(second)
          if receiver == "Def" && method.in?("name", "args", "visibility", "return_type", "annotation", "annotations")
            read_left.should be_false
            read_right.should be_false
          end
          if first != second && !(read_left && read_right)
            missing << "#{receiver}##{method} replay=#{replay}"
          end
          if ENV["CRYSTAL_PRINT_LISTING_TRIALS"]?
            puts "\nOBSERVE\t#{receiver}\t#{method}\t#{replay}\t#{first == second}\t#{read_left}\t#{read_right}"
          end
        end
      end
      missing.should be_empty
    end

    context "at the boundary of an inherited declaration" do
      it "keeps the identity in the recorded table and observes only the selected body" do
        program = semantic("class Parent\n  def a; 1; end\nend\nclass Child < Parent\n  def b; 2; end\nend", filename: "listed.cr").program
        owner = program.types["Child"]
        record = Crystal::InferReuse::SourceRecord.new
        program.infer_reuse_record = record
        rerun = Crystal::InferReuse::MacroRerun.new(program, nil, nil, Crystal::Nop.new, program, nil, nil, nil)
        record.method_list_frames.push(nil, false, rerun)
        list = Crystal::InferReuse.methods_for_macro(program, owner, "all_methods") { Crystal::TypeNode.all_methods(owner) }
        entries = record.method_list_frames.pop("").not_nil!.list_of_reads.first.list_of_defs
        original = program.types["Parent"].lookup_defs("a").first
        entries.any?(&.same?(original)).should be_true
        inherited = list.elements.map(&.as(Crystal::Def)).find! { |entry| entry.name == "a" }
        inherited.same?(original).should be_false
        record.list_of_def_body_reads.should be_empty
        inherited.body.same?(original.body).should be_true
        record.list_of_def_body_reads.map(&.name).should eq(["a"])
      end
    end

    context "just past the boundary of a method table" do
      it "preserves an unknown result for this expansion and refuses to reuse it" do
        program = Crystal::Program.new
        record = Crystal::InferReuse::SourceRecord.new
        program.infer_reuse_record = record
        result = Crystal::ArrayLiteral.new([Crystal::Nop.new] of Crystal::ASTNode)
        Crystal::InferReuse.methods_for_macro(program, program, "methods") { result }.same?(result).should be_true
        record.blocked_reason.should eq("a macro listed a non-method for #{program}")
        record.list_of_method_list_expansions.empty?.should be_true
        record.blocked_reason.nil?.should be_false
      end
    end
  end
end
