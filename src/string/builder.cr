require "io"

# Similar to `IO::Memory`, but optimized for building a single string.
#
# You should never have to deal with this class. Instead, use `String.build`.
class String::Builder < IO
  getter bytesize : Int32
  getter capacity : Int32
  @buffer : Pointer(UInt8)

  def self.build(capacity : Int = 64, &) : String
    builder = new(capacity)
    yield builder
    builder.to_s
  end

  # Chomps the last byte from the string buffer.
  # If the byte is `'\n'` and there's a `'\r'` before it, it is also removed.
  def chomp!(byte : UInt8) : self
    if bytesize > 0 && buffer[bytesize - 1] == byte
      back(1)

      if byte === '\n' && bytesize > 0 && buffer[bytesize - 1] === '\r'
        back(1)
      end
    end
    self
  end

  def to_s : String
    raise "Can only invoke 'to_s' once on String::Builder" if @finished
    @finished = true

    real_bytesize = real_bytesize()
    @buffer[real_bytesize] = 0_u8
    real_bytesize += 1

    # Try to reclaim some memory if capacity is bigger than what we need
    if @capacity > real_bytesize
      resize_to_capacity(real_bytesize)
    end

    String.set_crystal_type_id(@buffer)
    str = @buffer.as(String)
    str.initialize_header(bytesize)
    str
  end
end

require "./builder/buffer"
