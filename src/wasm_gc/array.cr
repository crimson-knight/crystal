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
  def size : Int32
    @size.to_i32!
  end

  # :nodoc:
  # Returns the same number in the type that the managed buffer uses.
  def wasm_size : UInt32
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

  # Counts a negative index back from the end.
  def [](index : Int32) : T
    self[position_of(index)]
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
    self[position_of(index)]?
  end

  # Returns the first unused position for an index before the first element,
  # so that both readers treat it like any other index out of bounds.
  private def position_of(index : Int32) : UInt32
    index += size if index < 0
    index < 0 ? @size : index.to_u32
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
