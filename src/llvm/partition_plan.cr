# A module split into parts by `LLVM::Module#plan_partitions`: the promoted
# module's bitcode, written once, and what each part keeps of it.
class LLVM::PartitionPlan
  @disposed = false

  def initialize(@unwrap : LibLLVMExt::PartitionPlanRef)
  end

  # The bitcode of the part at *index*, read out of the plan's bitcode in an
  # LLVM context of its own, which loads only the bodies of the part's
  # functions: several threads can read parts at the same time. The caller
  # owns the buffer and disposes of it.
  def part_bitcode(index : Int32) : MemoryBuffer
    buffer = LibLLVMExt.partition_plan_part_bitcode(self, index, out error_message)
    if buffer.null?
      message = error_message ? String.new(error_message) : "unknown error"
      LibLLVM.dispose_message(error_message) if error_message
      raise "BUG: failed to read release partition #{index}: #{message}"
    end
    MemoryBuffer.new(buffer)
  end

  # Frees the plan and its bitcode. A plan is disposed of once; later calls
  # do nothing.
  def dispose : Nil
    return if @disposed

    @disposed = true
    LibLLVMExt.dispose_partition_plan(self)
  end

  def finalize
    dispose
  end

  # :nodoc:
  def to_unsafe
    @unwrap
  end
end
