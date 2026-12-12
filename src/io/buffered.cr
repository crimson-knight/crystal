# The `IO::Buffered` mixin enhances an `IO` with input/output buffering.
#
# The buffering behaviour can be turned on/off with the `#sync=` and
# `#read_buffering=` methods.
#
# Additionally, several methods, like `#gets`, are implemented in a more
# efficient way.
module IO::Buffered
  @in_buffer = Pointer(UInt8).null
  @out_buffer = Pointer(UInt8).null
  @in_buffer_rem = Bytes.empty
  @out_count = 0
  @sync = false
  @read_buffering = true
  @flush_on_newline = false
  @buffer_size = IO::DEFAULT_BUFFER_SIZE

  # Reads at most *slice.size* bytes from the wrapped `IO` into *slice*.
  # Returns the number of bytes read.
  #
  # TODO: Add return type restriction `Int32`
  abstract def unbuffered_read(slice : Bytes)

  # Writes *slice* entirely into the wrapped `IO`.
  #
  # TODO: Add return type restriction `Nil`
  abstract def unbuffered_write(slice : Bytes)

  # Flushes the wrapped `IO`.
  #
  # TODO: Add return type restriction `Nil`
  abstract def unbuffered_flush

  # Closes the wrapped `IO`.
  #
  # TODO: Add return type restriction `Nil`
  abstract def unbuffered_close

  # Rewinds the wrapped `IO`.
  #
  # TODO: Add return type restriction `Nil`
  abstract def unbuffered_rewind

  # Return the buffer size used
  def buffer_size : Int32
    @buffer_size
  end

  # Set the buffer size of both the read and write buffer
  # Cannot be changed after any of the buffers have been allocated
  def buffer_size=(value)
    if (@in_buffer || @out_buffer) && (buffer_size != value)
      raise ArgumentError.new("Cannot change buffer_size after buffers have been allocated")
    end
    @buffer_size = value
  end

  # Returns the current position (in bytes) in this `IO`.
  #
  # ```
  # File.write("testfile", "hello")
  #
  # file = File.new("testfile")
  # file.pos     # => 0
  # file.gets(2) # => "he"
  # file.pos     # => 2
  # ```
  def pos : Int64
    flush
    in_rem = @in_buffer_rem.size

    # TODO In 2.0 we should make `unbuffered_pos` an abstract method of Buffered
    if self.responds_to?(:unbuffered_pos)
      self.unbuffered_pos - in_rem
    else
      super - in_rem
    end
  end

  # Flushes any buffered data and the underlying `IO`. Returns `self`.
  def flush : self
    unbuffered_write(Slice.new(out_buffer, @out_count)) if @out_count > 0
    unbuffered_flush
    @out_count = 0
    self
  end

  # Rewinds the underlying `IO`. Returns `self`.
  def rewind : self
    unbuffered_rewind
    @in_buffer_rem = Bytes.empty
    self
  end
end

require "./buffered/transfer"
