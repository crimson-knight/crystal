# crystal: strict

class ::String
  # Returns the number of UTF-8 bytes in this string.
  @[Primitive(:wasm_gc_string_size)]
  def bytesize : Int32
  end

  # :nodoc:
  # Returns the same number in the type that the managed buffer uses.
  @[Primitive(:wasm_gc_string_size)]
  def wasm_bytesize : UInt32
  end

  # Reads one unsigned byte, raising for an out-of-bounds index.
  def byte_at(index : UInt32) : UInt8
    raise IndexError.new("Index out of bounds") if index >= wasm_bytesize
    wasm_bytes[index]
  end

  # :ditto:
  def byte_at(index : UInt8) : UInt8
    byte_at(index.to_u32)
  end

  # Returns nil when the byte lies beyond the string.
  def byte_at?(index : UInt32) : UInt8?
    wasm_bytes[index] if index < wasm_bytesize
  end

  # :ditto:
  def byte_at?(index : UInt8) : UInt8?
    byte_at?(index.to_u32)
  end

  # Compares bytes so separately constructed strings can address one key.
  def ==(other : String) : Bool
    return false if wasm_bytesize != other.wasm_bytesize
    index = 0_u32
    while index < wasm_bytesize
      return false if wasm_bytes[index] != other.wasm_bytes[index]
      index += 1_u32
    end
    true
  end

  # Appends only beyond the live prefix, so previous snapshots remain valid.
  class Builder
    @buffer : Buffer(UInt8)
    @size : UInt32

    # Creates an empty builder with *capacity* bytes of initial storage.
    def initialize(capacity : UInt32 = 64_u32)
      @buffer = Buffer(UInt8).new(capacity)
      @size = 0_u32
    end

    # Reserves the entire append before publishing a new size.
    def <<(text : String) : self
      required = @size + text.wasm_bytesize
      capacity = @buffer.size
      if required > capacity
        capacity = 1_u32 if capacity == 0_u32
        while capacity < required
          capacity *= 2_u32
        end
        @buffer = @buffer.resized(capacity, @size)
      end
      @buffer.copy_from(text.wasm_bytes, @size, text.wasm_bytesize)
      @size = required
      self
    end

    # Trims only when more than half of a large buffer would go unused.
    def to_s : String
      bytes = @buffer
      if bytes.size > 256_u32 && bytes.size - @size > @size
        bytes = bytes.resized(@size, @size)
      end
      String.from_buffer(bytes, @size)
    end
  end
end
