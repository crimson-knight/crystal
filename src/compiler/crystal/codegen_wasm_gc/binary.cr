# crystal: strict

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

  # Encodes a u32 size or index.
  def unsigned(value : UInt32) : Nil
    while value >= 128
      @stream.write_byte((value & 127).to_u8 | 0x80_u8)
      value >>= 7
    end
    @stream.write_byte(value.to_u8)
  end

  # Emits a nonnegative i32.const. Bit 6 in the last group is the sign.
  def length_constant(length : UInt32) : Nil
    @stream.write_byte(0x41_u8)
    while length >= 64
      @stream.write_byte((length & 127).to_u8 | 0x80_u8)
      length >>= 7
    end
    @stream.write_byte(length.to_u8)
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
