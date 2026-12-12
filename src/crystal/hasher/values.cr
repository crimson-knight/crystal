# crystal: strict

struct Crystal::Hasher
  def initialize(@a : UInt64 = @@seed[0], @b : UInt64 = @@seed[1])
  end

  private def permute(v : UInt64) : self
    @a = (@a ^ v).rotate_left(32) &* C1
    @b = (@b.rotate_left(32) ^ v) &* C2
    self
  end

  def result : UInt64
    a, b = @a, @b
    a ^= (a >> 23) ^ (a >> 40)
    b ^= (b >> 23) ^ (b >> 40)
    a &*= C1
    b &*= C2
    a ^= a >> 32
    b ^= b >> 32
    a &+ b
  end

  def self.reduce_num(value : Int8 | Int16 | Int32) : UInt64
    value.to_u64!
  end

  def self.reduce_num(value : UInt8 | UInt16 | UInt32) : UInt64
    value.to_u64
  end

  def self.reduce_num(value : Int::Unsigned) : UInt64
    value.remainder(HASH_MODULUS).to_u64
  end

  def self.reduce_num(value : Int) : UInt64
    # The result of `remainder(HASH_MODULUS)` is a 64-bit integer,
    # and thus guaranteed to fit into `UInt64`
    value.remainder(HASH_MODULUS).to_u64!
  end

  def self.reduce_num(value : Float) : UInt64
    float_normalize_wrap(value) do |value|
      frac, exp = Math.frexp value
      float_normalize_reference(value, frac, exp)
    end
  end

  def nil : self
    @a &+= @b
    @b &+= 1
    self
  end

  def bool(value : Bool) : self
    (value ? 1 : 0).hash(self)
  end

  def number(value : Number) : self
    permute(Hasher.reduce_num(value))
  end

  def char(value : Char) : self
    value.ord.hash(self)
  end

  def enum(value : Enum) : self
    value.value.hash(self)
  end

  def symbol(value : Symbol) : self
    value.to_i.hash(self)
  end

  def reference(value : Reference) : self
    permute(value.object_id.to_u64)
  end

  def string(value : String) : self
    bytes(value.to_slice)
  end

  def bytes(value : Bytes) : self
    size = value.size
    ptr = value.to_unsafe
    if size <= 0
      last = 0_u64
    elsif size <= 3
      last = read_u24(ptr, size)
    elsif size <= 7
      last = read_u32(ptr)
      last |= read_u32(ptr + (size & 3)) << 32
    else
      while size >= 8
        permute(read_u64(ptr))
        ptr += 8
        size -= 8
      end
      last = read_u64(ptr - (8 - size))
    end
    @a ^= size
    @b ^= size
    permute(last)
    self
  end
end
