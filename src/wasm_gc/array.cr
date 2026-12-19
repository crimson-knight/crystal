# crystal: strict

# Stores a contiguous prefix of initialized elements in a managed buffer.
class ::Array(T)
  @buffer : Buffer(T)
  @size : UInt32

  def initialize(capacity : UInt32 = 0_u32)
    @buffer = Buffer(T).new(capacity)
    @size = 0_u32
  end

  def initialize(capacity : UInt8)
    initialize(capacity.to_u32)
  end

  # Returns the number of initialized elements.
  def size : UInt32
    @size
  end

  # Appends one element, copying the entire used prefix on growth.
  def <<(value : T) : self
    if @size == @buffer.size
      capacity = @size == 0_u32 ? 1_u32 : @size * 2_u32
      @buffer = @buffer.resized(capacity, @size)
    end
    @buffer[@size] = value
    @size += 1_u32
    self
  end

  # Returns the element at *index*, raising for an unused slot.
  def [](index : UInt32) : T
    raise IndexError.new("Index out of bounds") if index >= @size
    @buffer[index]
  end

  # :ditto:
  def [](index : UInt8) : T
    self[index.to_u32]
  end

  # Returns nil for an index past the last element.
  def []?(index : UInt32) : T?
    @buffer[index] if index < @size
  end

  # :ditto:
  def []?(index : UInt8) : T?
    self[index.to_u32]?
  end

  # Replaces an existing element while preserving the logical size.
  def []=(index : UInt32, value : T) : T
    raise IndexError.new("Index out of bounds") if index >= @size
    @buffer[index] = value
  end

  # :nodoc:
  # Makes an independent, exact-length snapshot for String::Builder.
  def to_buffer : Buffer(T)
    @buffer.resized(@size, @size)
  end
end
