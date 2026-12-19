# crystal: strict

class ::String
  # Returns the number of UTF-8 bytes in this string.
  def bytesize : UInt32
    wasm_bytes.size
  end

  # Reads one unsigned byte, raising for an out-of-bounds index.
  def byte_at(index : UInt32) : UInt8
    raise IndexError.new("Index out of bounds") if index >= bytesize
    wasm_bytes[index]
  end

  # :ditto:
  def byte_at(index : UInt8) : UInt8
    byte_at(index.to_u32)
  end

  # Returns nil when the byte lies beyond the string.
  def byte_at?(index : UInt32) : UInt8?
    wasm_bytes[index] if index < bytesize
  end

  # :ditto:
  def byte_at?(index : UInt8) : UInt8?
    byte_at?(index.to_u32)
  end

  # Compares bytes so separately constructed strings can address one key.
  def ==(other : String) : Bool
    return false if bytesize != other.bytesize
    index = 0_u32
    while index < bytesize
      return false if wasm_bytes[index] != other.wasm_bytes[index]
      index += 1_u32
    end
    true
  end

  # Accumulates UTF-8 bytes in a growing managed array.
  class Builder
    @list_of_bytes : Array(UInt8)

    def initialize
      @list_of_bytes = Array(UInt8).new
    end

    # Appends the bytes of *text* in order.
    def <<(text : String) : self
      index = 0_u32
      while index < text.bytesize
        @list_of_bytes << text.byte_at(index)
        index += 1_u32
      end
      self
    end

    # Returns a string independent of future appends.
    def to_s : String
      String.from_buffer(@list_of_bytes.to_buffer)
    end
  end
end
