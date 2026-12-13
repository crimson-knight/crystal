# A module split into parts by `LLVM::Module#plan_partitions`: the promoted
# module's bitcode, written once, and what each part keeps of it.
class LLVM::PartitionPlan
  # Raised when reading a disposed plan or when LLVM cannot materialize a
  # partition, including an index beyond the last part.
  class Error < Exception
  end

  private BLAKE3_DIGEST_BYTESIZE = 32

  @disposed = false

  def initialize(@unwrap : LibLLVMExt::PartitionPlanRef)
  end

  # The bitcode of the part at *index*, read out of the plan's bitcode in an
  # LLVM context of its own, which loads only the bodies of the part's
  # functions: several threads can read parts at the same time. The caller
  # owns the buffer and disposes of it.
  #
  # Raises `ArgumentError` when *index* is negative, and raises `Error` when the plan
  # has been disposed or *index* is out of range.
  def part_bitcode(index : Int32) : MemoryBuffer
    part_bitcode(unsigned_index(index))
  end

  # Reads a part by its native unsigned index. The caller owns and disposes
  # of the returned buffer. Raises `Error` for a missing part or a disposed plan.
  #
  # ```
  # buffer = plan.part_bitcode(0_u32)
  # begin
  #   LLVM::Blake3.hexdigest(buffer.to_slice)
  # ensure
  #   buffer.dispose
  # end
  # ```
  def part_bitcode(index : UInt32) : MemoryBuffer
    part_index = checked_index(index)
    buffer = LibLLVMExt.partition_plan_part_bitcode(self, part_index, out error_message)
    if buffer.null?
      raise_read_error(part_index, error_message)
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
  # Raises `ArgumentError` when *index* is negative, and raises `Error` when the plan
  # has been disposed or *index* is out of range.
  def load_part(index : Int32, *, hashes : Bool = true) : {Context, Module, String?}
    load_part(unsigned_index(index), hashes: hashes)
  end

  # Materializes a part by its native unsigned index, optionally computing
  # its BLAKE3 digest. The caller owns the fresh context and disposes of
  # it after using the module. The digest is `nil` when *hashes* is false.
  # Raises `Error` for a missing part or a disposed plan.
  #
  # ```
  # context, mod, _ = plan.load_part(0_u32, hashes: false)
  # begin
  #   mod.verify
  # ensure
  #   context.dispose
  # end
  # ```
  def load_part(index : UInt32, *, hashes : Bool = true) : {Context, Module, String?}
    part_index = checked_index(index)
    context = Context.new
    digest = uninitialized UInt8[BLAKE3_DIGEST_BYTESIZE]
    hash_ptr = hashes ? digest.to_unsafe : Pointer(UInt8).null
    module_ref = LibLLVMExt.partition_plan_part_module(self, part_index, context, hash_ptr, out error_message)
    if module_ref.null?
      context.dispose
      raise_read_error(part_index, error_message)
    end
    {context, Module.new(module_ref, context), hashes ? digest.to_slice.hexstring : nil}
  end

  private def check_live : Nil
    raise Error.new("BUG: release partition plan was disposed") if @disposed
  end

  private def unsigned_index(index : Int32) : UInt32
    if index < 0
      check_live
      raise ArgumentError.new("release partition index cannot be negative: #{index}")
    end
    index.to_u32
  end

  private def checked_index(index : UInt32) : UInt32
    check_live
    index
  end

  private def raise_read_error(index : UInt32, error_message : UInt8*) : NoReturn
    message = error_message ? LLVM.string_and_dispose(error_message) : "unknown error"
    raise Error.new("BUG: failed to read release partition #{index}: #{message}")
  end

  # The size of the promoted module's bitcode, which the parts read from:
  # about the size of the whole program's bitcode. Raises `Error` after disposal.
  def bitcode_bytesize : UInt64
    check_live
    LibLLVMExt.partition_plan_bitcode_size(self).to_u64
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
