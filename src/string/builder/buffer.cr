# crystal: strict

class String::Builder
  def initialize(capacity : Int = 64)
    String.check_capacity_in_bounds(capacity)

    # Make sure to also be able to hold
    # the header size plus the trailing zero byte
    capacity += String::HEADER_SIZE + 1

    @buffer = GC.malloc_atomic(capacity.to_u32).as(UInt8*)
    @bytesize = 0
    @capacity = capacity.to_i
    @finished = false
  end

  def self.new(string : String) : self
    io = new(string.bytesize)
    io << string
    io
  end

  @[Override]
  def read(slice : Bytes) : NoReturn
    raise "Not implemented"
  end

  @[Override]
  def write(slice : Bytes) : Nil
    return if slice.empty?

    count = slice.size

    increase_capacity_by count
    slice.copy_to(@buffer + real_bytesize, count)
    @bytesize += count
  end

  @[Override]
  def write_byte(byte : UInt8) : Nil
    increase_capacity_by 1
    @buffer[real_bytesize] = byte

    @bytesize += 1

    nil
  end

  @[Override]
  def write_string(slice : Bytes) : Nil
    write(slice)
  end

  @[Override]
  def set_encoding(encoding : String, invalid : Symbol? = nil) : Nil
    unless utf8_encoding?(encoding, invalid)
      raise "Can't change encoding of String::Builder"
    end
  end

  def buffer : Pointer(UInt8)
    @buffer + String::HEADER_SIZE
  end

  def empty? : Bool
    @bytesize == 0
  end

  # Moves the write pointer, and the resulting string bytesize,
  # by the given *amount*.
  def back(amount : Int) : Int32
    unless 0 <= amount <= @bytesize
      raise ArgumentError.new "Invalid back amount"
    end

    @bytesize -= amount
  end

  private def real_bytesize : Int32
    @bytesize + String::HEADER_SIZE
  end

  private def increase_capacity_by(count : Int32) : Nil
    raise IO::EOFError.new if count >= Int32::MAX - real_bytesize - 1

    new_bytesize = real_bytesize + count + 1
    return if new_bytesize <= @capacity

    new_capacity = calculate_new_capacity(new_bytesize)
    resize_to_capacity(new_capacity)
  end

  private def calculate_new_capacity(new_bytesize : Int32) : Int32
    # If the new bytesize is bigger than 1 << 30, the next power of two would
    # be 1 << 31, which is out of range for Int32.
    # So we limit the capacity to Int32::MAX in order to be able to use the
    # range (1 << 30) < new_bytesize < Int32::MAX
    return Int32::MAX if new_bytesize > 1 << 30

    Math.pw2ceil(new_bytesize)
  end

  private def resize_to_capacity(capacity : Int32) : Nil
    @capacity = capacity
    @buffer = GC.realloc(@buffer, @capacity)
  end
end
