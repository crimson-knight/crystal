# crystal: strict

# Lowers typed Crystal programs to WebAssembly GC modules.
module Crystal::WasmGC
  # :nodoc:
  # Identifies a heap type by its zero-based module type index and nullability.
  record HeapRef, index : UInt32, nullable : Bool = true
  # :nodoc:
  # Represents a one-byte storage code or an indexed heap reference.
  alias Storage = UInt8 | HeapRef
end

# Writes WebAssembly instructions, sections and length-prefixed byte vectors.
# Signed values use signed LEB128. Heap type indices use the signed heap
# type encoding even when the underlying module index is unsigned.
class Crystal::WasmGC::Binary
  @stream = IO::Memory.new

  # Returns a view of the bytes written so far.
  def bytes : Bytes
    @stream.to_slice
  end

  # Appends a sequence of opcodes or immediate bytes.
  def raw(payload : Bytes) : Nil
    @stream.write(payload)
  end

  # Encodes a reference with a signed LEB33 heap index, including indices above 63.
  def heap_type(reference : HeapRef) : Nil
    byte(reference.nullable ? 0x63_u8 : 0x64_u8)
    signed64(reference.index.to_i64)
  end

  # Writes a single immediate byte.
  def byte(value : UInt8) : Nil
    @stream.write_byte(value)
  end

  # Writes the single opcode byte.
  def op(opcode : UInt8) : Nil
    byte(opcode)
  end

  # Writes the GC prefix and a u32 subopcode in unsigned LEB128.
  def gc(opcode : UInt32) : Nil
    byte(0xfb)
    unsigned(opcode)
  end

  # Encodes a u32 size or index.
  def unsigned(value : UInt32) : Nil
    unsigned64(value.to_u64)
  end

  # Writes an unsigned LEB128 integer in its shortest encoding.
  def unsigned64(value : UInt64) : Nil
    while value >= 128
      @stream.write_byte((value & 127).to_u8 | 0x80_u8)
      value >>= 7
    end
    @stream.write_byte(value.to_u8)
  end

  # Encodes a signed i32 immediate.
  def signed(value : Int32) : Nil
    signed64(value.to_i64)
  end

  # Writes a signed LEB128 integer, preserving the sign in the last group.
  def signed64(value : Int64) : Nil
    while value < -64 || value > 63
      byte((value & 127).to_u8 | 0x80_u8)
      value >>= 7
    end
    byte((value & 127).to_u8)
  end

  # Writes an IEEE 754 double in WebAssembly byte order.
  def float64(value : Float64) : Nil
    value.to_io(@stream, IO::ByteFormat::LittleEndian)
  end

  # Emits the byte count as an i32 constant. Raises `ArgumentError` if the
  # count exceeds `Int32::MAX`, the largest Crystal byte slice length.
  def length_constant(length : UInt32) : Nil
    raise ArgumentError.new("WasmGC length exceeds Int32::MAX") if length > Int32::MAX
    op(0x41)
    signed(length.to_i32)
  end

  # Writes the one-byte section ID, the payload size in bytes and the
  # payload produced by *emit*. Propagates errors from the block.
  def section(id : UInt8, &emit : Binary -> Nil) : Nil
    payload = Binary.new
    emit.call(payload)
    @stream.write_byte(id)
    vector(payload.bytes)
  end

  # Writes a byte vector including its length.
  def vector(payload : Bytes) : Nil
    unsigned(payload.size.to_u32)
    raw(payload)
  end
end
