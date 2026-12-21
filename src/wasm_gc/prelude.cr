# crystal: strict
# Numeric operators, conversions and Proc#call are shared with the native
# frontend. The backend supplies the managed implementations below.
require "primitives"

# Writes a line to standard output through crystal_host.write.
@[Primitive(:wasm_gc_puts)]
def puts(value : String) : Nil
end

# Writes a signed decimal integer followed by a newline.
@[Primitive(:wasm_gc_puts)]
def puts(value : Int32) : Nil
end

# Writes a decimal byte followed by a newline.
@[Primitive(:wasm_gc_puts)]
def puts(value : UInt8) : Nil
end

# Writes an unsigned decimal integer followed by a newline.
@[Primitive(:wasm_gc_puts)]
def puts(value : UInt16) : Nil
end

# :ditto:
@[Primitive(:wasm_gc_puts)]
def puts(value : UInt32) : Nil
end

{% for type in [Int8, Int16, Int64, UInt64, Float32, Char, Bool] %}
  # Writes one scalar followed by a newline.
  @[Primitive(:wasm_gc_puts)]
  def puts(value : {{type}}) : Nil
  end
{% end %}

# Writes a floating-point value followed by a newline.
@[Primitive(:wasm_gc_puts)]
def puts(value : Float64) : Nil
end

# Holds a managed error message across throw, rescue and ensure.
class ::Exception
  def initialize(@message : String)
  end

  # Returns the text supplied when this exception was raised.
  def message : String
    @message
  end
end

# Signals that a checked arithmetic result is out of range.
class OverflowError < Exception
end

# Signals an index outside the used portion of an array or string.
class IndexError < Exception
end

# Signals a missing key in a managed hash.
class KeyError < Exception
end

# Raises an exception with the given message.
@[Primitive(:wasm_gc_raise)]
@[Raises]
def raise(message : String) : NoReturn
end

# Throws the supplied exception, preserving its dynamic type.
@[Primitive(:wasm_gc_raise)]
@[Raises]
def raise(exception : Exception) : NoReturn
end

# A fixed-size, collector-traced array. Only the containers below access
# these slots. Their logical sizes bound reads of initialized elements.
class Buffer(T)
  # Allocates *size* slots, packing UInt8 elements into bytes.
  @[Primitive(:wasm_gc_buffer_new)]
  def self.new(size : UInt32) : Buffer(T)
  end

  # Returns the number of allocated slots.
  @[Primitive(:wasm_gc_buffer_size)]
  def size : UInt32
  end

  # Loads one initialized slot.
  @[Primitive(:wasm_gc_buffer_get)]
  def [](index : UInt32) : T
  end

  # Stores one slot and returns the inserted value.
  @[Primitive(:wasm_gc_buffer_set)]
  def []=(index : UInt32, value : T) : T
  end

  # Copies the initialized prefix before publishing a replacement buffer.
  def resized(capacity : UInt32, count : UInt32) : Buffer(T)
    raise IndexError.new("Invalid buffer prefix") if count > size
    raise IndexError.new("Invalid buffer prefix") if count > capacity
    replacement = Buffer(T).new(capacity)
    position = 0_u32
    while position < count
      replacement[position] = self[position]
      position += 1_u32
    end
    replacement
  end
end

# Bind directly to the String type installed by Crystal::Program. This
# prelude supplies its storage operations for the managed target.
class ::String
  # :nodoc:
  # Exposes the packed byte array to the prelude's string operations.
  @[Primitive(:wasm_gc_string_bytes)]
  def wasm_bytes : Buffer(UInt8)
  end

  # :nodoc:
  # Takes ownership of an exact-length packed byte array.
  @[Primitive(:wasm_gc_string_new)]
  def self.from_buffer(bytes : Buffer(UInt8)) : String
  end
end

require "./array"
require "./string"
require "./string_build"
require "./hash"
