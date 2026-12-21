# crystal: strict

module Crystal::WasmGC
  record HeapRef, index : UInt32, nullable : Bool = true
  alias Storage = UInt8 | HeapRef
end

# Writes length-prefixed WebAssembly sections and vectors.
class Crystal::WasmGC::Binary
  @stream = IO::Memory.new

  # Returns the bytes written so far.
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

  # Writes an instruction opcode.
  def op(opcode : UInt8) : Nil
    byte(opcode)
  end

  # Writes a GC instruction's prefix and unsigned extended opcode.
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

  # Preserves bit 6 as the sign of the last seven-bit group.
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

  # Emits a nonnegative i32.const for the size of a Crystal byte slice.
  def length_constant(length : UInt32) : Nil
    raise ArgumentError.new("WasmGC length exceeds Int32::MAX") if length > Int32::MAX
    op(0x41)
    signed(length.to_i32)
  end

  # Emits a section with its encoded byte size.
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
