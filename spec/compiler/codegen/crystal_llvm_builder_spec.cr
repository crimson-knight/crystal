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
