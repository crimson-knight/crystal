require "spec"
require "llvm"

describe LLVM::BasicBlock do
  describe "#terminated?" do
    it "is false for an unset block" do
      LLVM::BasicBlock.null.terminated?.should be_false
      LLVM::Context.new.new_builder.insert_block.terminated?.should be_false
    end

    it "is true only once the block ends in a terminator" do
      context = LLVM::Context.new
      mod = context.new_module("terminated")
      function = mod.functions.add("walk", LLVM::Type.function([] of LLVM::Type, context.void))
      block = function.basic_blocks.append("entry")
      builder = context.new_builder
      builder.position_at_end(block)
      block.terminated?.should be_false

      builder.alloca(context.int32)
      block.terminated?.should be_false

      builder.ret
      block.terminated?.should be_true
      mod.verify
    end
  end
end
