# crystal: strict
require "../../spec_helper"

private def new_position_fixture : {Crystal::CrystalLLVMBuilder, LLVM::Module, LLVM::Function}
  context = LLVM::Context.new
  mod = context.new_module("position")
  signature = LLVM::Type.function([] of LLVM::Type, context.void)
  function = mod.functions.add("test", signature)
  typer = Crystal::LLVMTyper.new(Crystal::Program.new, context)
  builder = Crystal::CrystalLLVMBuilder.new(context.new_builder, typer, -> { Crystal::LLVMTypedFunction.new(signature, function) })
  {builder, mod, function}
end

# What a walk can do to the two blocks of a function. `Declare*` stands for
# `LLVM::DIBuilder`, which writes to a block without moving the builder.
# It is not private: `.values` names each member from `src/enum.cr`, where a
# type private to this file is unknown.
enum BuilderBlockMove
  SelectFirst
  SelectSecond
  SelectNone
  Add
  Return
  DeclareInFirst
  DeclareInSecond
end

# The facts of a walk: which block is selected (none at the start), how many
# instructions each block holds and which blocks have returned.
private class BlockWalk
  getter selected : UInt8? = nil
  getter instruction_counts = [0_u8, 0_u8]
  getter returned = [false, false]

  # A block takes instructions until it returns. An unset position takes none.
  def allows?(move : BuilderBlockMove) : Bool
    case move
    in .select_first?, .select_second?, .select_none? then true
    in .add?, .return?                                then !@selected.nil?
    in .declare_in_first?                             then !@returned[0]
    in .declare_in_second?                            then !@returned[1]
    end
  end

  def apply(move : BuilderBlockMove) : Nil
    case move
    in .select_first?      then @selected = 0_u8
    in .select_second?     then @selected = 1_u8
    in .select_none?       then @selected = nil
    in .declare_in_first?  then @instruction_counts[0] += 1
    in .declare_in_second? then @instruction_counts[1] += 1
    in .add?, .return?
      if (selected = @selected) && !@returned[selected]
        @instruction_counts[selected] += 1
        @returned[selected] = move.return?
      end
    end
  end

  # The builder is closed exactly when the selected block has returned.
  def closed? : Bool
    (selected = @selected) ? @returned[selected] : false
  end
end

# Plays *list_of_moves* on a new function and compares the builder and both
# blocks with the facts after the last move. Returns whether it was allowed.
private def play_block_moves(mod : LLVM::Module, typer : Crystal::LLVMTyper, signature : LLVM::Type,
                             raw_builder : LLVM::Builder, other_builder : LLVM::Builder,
                             list_of_moves : Array(BuilderBlockMove)) : Bool
  function = mod.functions.add("walk", signature)
  unset = LLVM::BasicBlock.null
  raw_builder.position_at_end(unset)
  builder = Crystal::CrystalLLVMBuilder.new(raw_builder, typer, -> { Crystal::LLVMTypedFunction.new(signature, function) })
  blocks = [function.basic_blocks.append("first"), function.basic_blocks.append("second")]
  walk = BlockWalk.new

  list_of_moves.each do |move|
    return false unless walk.allows?(move)
    walk.apply(move)

    case move
    in .select_first?      then builder.position_at_end(blocks[0])
    in .select_second?     then builder.position_at_end(blocks[1])
    in .select_none?       then builder.position_at_end(unset)
    in .add?               then builder.alloca(mod.context.int32)
    in .return?            then builder.ret
    in .declare_in_first?  then declare_in(blocks[0], other_builder, mod.context.int32)
    in .declare_in_second? then declare_in(blocks[1], other_builder, mod.context.int32)
    end
  end

  facts = {walk.closed?, walk.instruction_counts, walk.returned}
  found = {builder.end, blocks.map(&.instructions.size), blocks.map(&.terminated?)}
  fail "after #{list_of_moves.join(", ")}: expected #{facts}, got #{found}" unless found == facts
  true
ensure
  function.try &.delete
end

# Writes to *block* as `LLVM::DIBuilder` does, past the builder under test.
private def declare_in(block : LLVM::BasicBlock, other_builder : LLVM::Builder, type : LLVM::Type) : Nil
  other_builder.position_at_end(block)
  other_builder.alloca(type)
end

describe Crystal::CrystalLLVMBuilder do
  describe "#position_at_end" do
    it "resumes an unfinished block after generating a different block" do
      builder, mod, function = new_position_fixture
      entry = function.basic_blocks.append("entry")
      target = function.basic_blocks.append("target")

      builder.position_at_end(entry)
      slot = builder.alloca(mod.context.int32)
      builder.end.should be_false
      builder.position_at_end(target)
      original = builder.ret
      builder.end.should be_true

      builder.position_at_end(entry)
      builder.end.should be_false
      branch = builder.br(target)
      entry.instructions.to_a.should eq([slot, branch])

      builder.position_at_end(target)
      builder.end.should be_true
      builder.ret.should eq(builder.llvm_nil)
      target.instructions.to_a.should eq([original])
      mod.verify
    end

    it "opens an empty block that another builder wrote to in the meantime (#571)" do
      builder, mod, function = new_position_fixture
      entry = function.basic_blocks.append("entry")
      detour = function.basic_blocks.append("detour")

      builder.position_at_end(entry)
      builder.position_at_end(detour)
      declare_in(entry, mod.context.new_builder, mod.context.int32)

      builder.position_at_end(entry)
      builder.end.should be_false
      builder.ret
      entry.terminated?.should be_true
      entry.instructions.size.should eq(2)
      builder.position_at_end(detour)
      builder.ret
      mod.verify
    end

    it "is closed exactly when the selected block has returned, after every allowed order of up to six moves" do
      context = LLVM::Context.new
      mod = context.new_module("walk")
      signature = LLVM::Type.function([] of LLVM::Type, context.void)
      typer = Crystal::LLVMTyper.new(Crystal::Program.new, context)
      raw_builder = context.new_builder
      other_builder = context.new_builder

      # Every order grows by one move at a time. One that is refused is not
      # continued.
      orders = [[] of BuilderBlockMove]
      case_count = 0_u16
      6.times do
        orders = orders.flat_map do |order|
          BuilderBlockMove.values.compact_map do |move|
            longer = order + [move]
            longer if play_block_moves(mod, typer, signature, raw_builder, other_builder, longer)
          end
        end
        case_count += orders.size
      end
      # The order of #571 is among them.
      issue_order = [BuilderBlockMove::SelectFirst, BuilderBlockMove::SelectSecond, BuilderBlockMove::DeclareInFirst,
                     BuilderBlockMove::SelectFirst, BuilderBlockMove::Add, BuilderBlockMove::Return]
      orders.should contain(issue_order)
      case_count.should eq(52_130)
    end

    context "at the boundary of the first insertion" do
      it "restores an unset position before selecting an empty block" do
        builder, mod, function = new_position_fixture
        unset = builder.insert_block
        entry = function.basic_blocks.append("entry")
        builder.position_at_end(entry)
        builder.unreachable
        builder.end.should be_true
        builder.position_at_end(unset)
        builder.end.should be_false
        builder.insert_block.should eq(unset)

        other = function.basic_blocks.append("other")
        builder.position_at_end(other)
        builder.end.should be_false
        original = builder.ret
        other.instructions.to_a.should eq([original])
        mod.verify
      end
    end

    context "just past the boundary of a terminated block" do
      it "keeps the caller closed when reentering the main module ends its block" do
        result = semantic("nil")
        visitor = Crystal::CodeGenVisitor.new(result.program, result.node, debug: Crystal::Debug::None)
        builder = visitor.builder
        entry = builder.insert_block
        target = visitor.new_block("target")
        builder.end.should be_false

        branch = visitor.in_main do
          instruction = builder.br(target)
          builder.end.should be_true
          builder.position_at_end(target)
          builder.end.should be_false
          instruction
        end

        builder.insert_block.should eq(entry)
        builder.end.should be_true
        builder.ret.should eq(builder.llvm_nil)
        entry.instructions.to_a.should eq([branch])
        builder.position_at_end(target)
        visitor.finish
      end

      it "refuses a return after revisiting unreachable (#116)" do
        builder, mod, function = new_position_fixture
        entry = function.basic_blocks.append("entry")
        builder.position_at_end(entry)
        original = builder.unreachable
        builder.end.should be_true
        builder.position_at_end(entry)
        builder.end.should be_true
        builder.ret.should eq(builder.llvm_nil)
        entry.instructions.to_a.should eq([original])
        mod.verify
      end

      it "preserves both kinds of branch across repeated moves" do
        builder, mod, function = new_position_fixture
        entry = function.basic_blocks.append("entry")
        left = function.basic_blocks.append("left")
        right = function.basic_blocks.append("right")
        builder.position_at_end(entry)
        condition = builder.cond(mod.context.int1.const_int(1_u8), left, right)
        builder.end.should be_true
        builder.position_at_end(left)
        branch = builder.br(right)
        builder.position_at_end(right)
        builder.ret

        builder.position_at_end(left)
        builder.end.should be_true
        builder.unreachable.should be_nil
        left.instructions.to_a.should eq([branch])
        builder.position_at_end(entry)
        builder.end.should be_true
        builder.alloca(mod.context.int32).should eq(builder.llvm_nil)
        entry.instructions.to_a.should eq([condition])
        mod.verify
      end

      it "keeps a completed switch closed while filling the default block" do
        builder, mod, function = new_position_fixture
        entry = function.basic_blocks.append("entry")
        fallback = function.basic_blocks.append("fallback")
        builder.position_at_end(entry)
        builder.switch(mod.context.int32.const_int(0_u8), fallback, {} of LLVM::Value => LLVM::BasicBlock)
        builder.end.should be_true
        instructions = entry.instructions.to_a
        builder.position_at_end(fallback)
        builder.end.should be_false
        builder.ret
        builder.position_at_end(entry)
        builder.end.should be_true
        builder.unreachable.should be_nil
        entry.instructions.to_a.should eq(instructions)
        mod.verify
      end
    end
  end
end
