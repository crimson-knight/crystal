# A module split into parts by `LLVM::Module#plan_partitions`: the promoted
# module's bitcode, written once, and what each part keeps of it.
class LLVM::PartitionPlan
  private BLAKE3_DIGEST_BYTESIZE = 32

  @disposed = false

  def initialize(@unwrap : LibLLVMExt::PartitionPlanRef)
  end

  # The bitcode of the part at *index*, read out of the plan's bitcode in an
  # LLVM context of its own, which loads only the bodies of the part's
  # functions: several threads can read parts at the same time. The caller
  # owns the buffer and disposes of it.
  #
  # Raises `ArgumentError` when *index* is negative, and raises when the plan
  # has been disposed or *index* is out of range.
  def part_bitcode(index : Int32) : MemoryBuffer
    raise "BUG: release partition plan was disposed" if @disposed
    raise ArgumentError.new("release partition index cannot be negative: #{index}") if index < 0

    buffer = LibLLVMExt.partition_plan_part_bitcode(self, index.to_u32, out error_message)
    if buffer.null?
      message = error_message ? String.new(error_message) : "unknown error"
      LibLLVM.dispose_message(error_message) if error_message
      raise "BUG: failed to read release partition #{index}: #{message}"
    end
    MemoryBuffer.new(buffer)
  end

  # Materializes the part at *index* directly into a fresh `Context` without an
  # extra bitcode round-trip, returning `{context, module, bitcode_hash}` (the
  # caller owns *context* and disposes of it). Because the part is always
  # materialized into a fresh context, its serialized bitcode and digest cannot
  # be affected by identified struct names from prior context use.
  #
  # When *hashes* is true, *bitcode_hash* is the 64-character lowercase
  # hexadecimal BLAKE3 digest of the part's unoptimized bitcode (matching
  # `Crystal::BitcodeHash.of_part` on `#part_bitcode`); when *hashes* is false,
  # skips serializing and hashing the part's bitcode and returns `nil` for the
  # digest.
  #
  # Raises `ArgumentError` when *index* is negative, and raises when the plan
  # has been disposed or *index* is out of range.
  def load_part(index : Int32, *, hashes : Bool = true) : {Context, Module, String?}
    raise "BUG: release partition plan was disposed" if @disposed
    raise ArgumentError.new("release partition index cannot be negative: #{index}") if index < 0

    context = Context.new
    digest = uninitialized UInt8[BLAKE3_DIGEST_BYTESIZE]
    hash_ptr = hashes ? digest.to_unsafe : Pointer(UInt8).null
    module_ref = LibLLVMExt.partition_plan_part_module(self, index.to_u32, context, hash_ptr, out error_message)
    if module_ref.null?
      context.dispose
      message = error_message ? String.new(error_message) : "unknown error"
      LibLLVM.dispose_message(error_message) if error_message
      raise "BUG: failed to read release partition #{index}: #{message}"
    end
    {context, Module.new(module_ref, context), hashes ? digest.to_slice.hexstring : nil}
  end

  # The size of the promoted module's bitcode, which the parts read from:
  # about the size of the whole program's bitcode.
  def bitcode_bytesize : Int64
    LibLLVMExt.partition_plan_bitcode_size(self).to_i64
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
