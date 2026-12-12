require "c/string"

# A typed pointer to some memory.
#
# This is the only unsafe type in Crystal. If you are using a pointer, you are writing
# unsafe code because a pointer doesn't know where it's pointing to nor how much memory
# starting from it is valid. However, pointers make it possible to interface with C and
# to implement efficient data structures. For example, both `Array` and `Hash` are
# implemented using pointers.
#
# You can obtain pointers in four ways: `#new`, `#malloc`, `pointerof`, or by calling a C
# function that returns a pointer.
#
# `pointerof(x)`, where *x* is a variable or an instance variable, returns a pointer to
# that variable:
#
# ```
# x = 1
# ptr = pointerof(x)
# ptr.value = 2
# x # => 2
# ```
#
# Use `#value` to dereference the pointer.
#
# Note that a pointer is *falsey* if it's null (if its address is zero).
#
# When calling a C function that expects a pointer you can also pass `nil` instead of using
# `Pointer.null` to construct a null pointer.
#
# For a safe alternative, see `Slice`, which is a pointer with a size and with bounds checking.
struct Pointer(T)
  include Comparable(self)

  # Sets the value pointed at this pointer's address plus `offset * sizeof(T)`.
  #
  # ```
  # ptr = Pointer(Int32).malloc(4)
  # ptr.to_slice(4) # => Slice[0, 0, 0, 0]
  # ptr[1] = 42
  #
  # ptr2 = ptr + 1
  # ptr2.value       # => 42
  # ptr1.to_slice(4) # => Slice[0, 42, 0, 0]
  # ```
  def []=(offset : Int, value : T) : T
    (self + offset).value = value
  end

  # Swaps the contents pointed at the offsets *i* and *j*.
  #
  # ```
  # ptr = Pointer.malloc(4) { |i| i + 1 }
  # ptr[2] # => 3
  # ptr[3] # => 4
  # ptr.swap(2, 3)
  # ptr[2] # => 4
  # ptr[3] # => 3
  # ```
  def swap(i, j)
    self[i], self[j] = self[j], self[i]
  end

  # Returns the address of this pointer.
  #
  # ```
  # ptr = Pointer(Int32).new(1234)
  # ptr.hash # => 1234
  # ```
  def_hash address

  # Appends a string representation of this pointer to the given `IO`,
  # including its type and address in hexadecimal.
  #
  # ```
  # ptr1 = Pointer(Int32).new(1234)
  # ptr1.to_s # => "Pointer(Int32)@0x4d2"
  #
  # ptr2 = Pointer(Int32).new(0)
  # ptr2.to_s # => "Pointer(Int32).null"
  # ```
  def to_s(io : IO) : Nil
    io << {{ @type.name.stringify }}
    if address == 0
      io << ".null"
    else
      io << "@0x"
      address.to_s(io, 16)
    end
  end

  # Shuffles *count* consecutive values pointed by this pointer.
  #
  # ```
  # ptr = Pointer.malloc(4) { |i| i + 1 }
  # ptr.to_slice(4) # => Slice[1, 2, 3, 4]
  # ptr.shuffle!(4)
  # ptr.to_slice(4) # => Slice[3, 4, 1, 2]
  # ```
  def shuffle!(count : Int, random : Random? = nil)
    rng = random || Random.thread_default
    (count - 1).downto(1) do |i|
      j = rng.rand(i + 1)
      swap(i, j)
    end
    self
  end

  # Sets *count* consecutive values pointed by this pointer to the
  # values returned by the block.
  #
  # ```
  # ptr = Pointer.malloc(4) { |i| i + 1 }
  # ptr.to_slice(4) # => Slice[1, 2, 3, 4]
  # ptr.map!(4) { |value| value * 2 }
  # ptr.to_slice(4) # => Slice[2, 4, 6, 8]
  # ```
  def map!(count : Int, & : T -> T) : self
    fill(count) do |i|
      yield self[i]
    end
  end

  # Like `map!`, but yields 2 arguments, the element and its index
  #
  # Accepts an optional *offset* parameter, which tells it to start counting
  # from there.
  def map_with_index!(count : Int, offset = 0, &block) : self
    fill(count) do |i|
      yield self[i], offset + i
    end
  end

  # Yields *count* indices starting from `self` to the given block and then
  # assigns the block's output value in that position. Returns `self`.
  #
  # ```
  # ptr = Pointer(Int32).malloc(5) { |i| i }
  # ptr.to_slice(5) # => Slice[0, 1, 2, 3, 4]
  #
  # (ptr + 1).fill(3) { |i| i * i }
  # ptr.to_slice(5) # => Slice[0, 0, 1, 4, 4]
  #
  # (ptr + 1).fill(3, offset: 3) { |i| i * i }
  # ptr.to_slice(5) # => Slice[0, 9, 16, 25, 4]
  # ```
  def fill(count : Int, *, offset : Int = 0, &) : self
    count.times do |i|
      self[i] = yield i + offset
    end
    self
  end

  # :nodoc:
  #
  # This definition is required for the invalid `Pointer.new` method to not get
  # documented. This will never be called, the compiler will fail to compile.
  def initialize
    raise "can't create instance of a pointer type"
  end

  # Allocates `size * sizeof(T)` bytes from the system's heap initialized
  # to the value returned by the block (which is invoked once with each index in the range `0...size`)
  # and returns a pointer to the first byte from that memory.
  # The memory is allocated by the `GC`, so when there are
  # no pointers to this memory, it will be automatically freed.
  #
  # ```
  # # An Int32 occupies 4 bytes, so here we are requesting 16 bytes.
  # # i is an index in the range 0 .. 3
  # ptr = Pointer.malloc(4) { |i| i + 10 }
  # ptr[0] # => 10
  # ptr[1] # => 11
  # ptr[2] # => 12
  # ptr[3] # => 13
  # ```
  def self.malloc(size : Int, & : Int32 -> T) : Pointer(T)
    ptr = Pointer(T).malloc(size)
    ptr.fill(size) { |i| yield i }
  end
end

require "./pointer/memory"
require "./pointer/appender"
