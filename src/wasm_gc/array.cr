# crystal: strict

# Stores a contiguous prefix of initialized elements in a managed buffer.
class ::Array(T)
  include ArrayIteration(T)

  @buffer : Buffer(T)
  @size : UInt32

  # Creates an empty array with room for *capacity* elements.
  def initialize(capacity : UInt32 = 0_u32)
    @buffer = Buffer(T).new(capacity)
    @size = 0_u32
  end

  # Creates an empty array with the given element capacity, from 0 through 255.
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

  # Handles the default type of an integer literal without ambiguous casts.
  def [](index : Int32) : T
    self[checked_index(index)]
  end

  # Returns nil for an index past the last element.
  def []?(index : UInt32) : T?
    @buffer[index] if index < @size
  end

  # :ditto:
  def []?(index : UInt8) : T?
    self[index.to_u32]?
  end

  # :ditto:
  def []?(index : Int32) : T?
    self[checked_index(index)]?
  end

  private def checked_index(index : Int32) : UInt32
    raise IndexError.new("Expected a UInt32 array index") if index < 0
    index.to_u32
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
