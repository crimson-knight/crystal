require "./float_common"

module Float::FastFloat
  # the limb width: we want efficient multiplication of double the bits in
  # limb, or for 64-bit limbs, at least 64-bit multiplication where we can
  # extract the high and low parts efficiently. this is every 64-bit
  # architecture except for sparc, which emulates 128-bit multiplication.
  # we might have platforms where `CHAR_BIT` is not 8, so let's avoid
  # doing `8 * sizeof(limb)`.
  {% if flag?(:bits64) %}
    alias Limb = UInt64
    LIMB_BITS = 64
  {% else %}
    alias Limb = UInt32
    LIMB_BITS = 32
  {% end %}

  alias LimbSpan = Slice(Limb)

  # number of bits in a bigint. this needs to be at least the number
  # of bits required to store the largest bigint, which is
  # `log2(10**(digits + max_exp))`, or `log2(10**(767 + 342))`, or
  # ~3600 bits, so we round to 4000.
  BIGINT_BITS = 4000
  {% begin %}
    BIGINT_LIMBS = {{ BIGINT_BITS // LIMB_BITS }}
  {% end %}

  # vector-like type that is allocated on the stack. the entire
  # buffer is pre-allocated, and only the length changes.
  # NOTE(crystal): Deviates a lot from the original implementation to reuse
  # `Indexable` as much as possible. Contrast with `Crystal::SmallDeque` and
  # `Crystal::Tracing::BufferIO`
  struct Stackvec(Size)
    include Indexable::Mutable(Limb)

    @data = uninitialized Limb[Size]

    # we never need more than 150 limbs
    @length = 0_u16
  end

  # NOTE(crystal): returns also *truncated* by value (ditto below)
  def self.empty_hi64 : {UInt64, Bool}
    truncated = false
    {0_u64, truncated}
  end

  def self.uint64_hi64(r0 : UInt64) : {UInt64, Bool}
    truncated = false
    shl = r0.leading_zeros_count
    {r0.unsafe_shl(shl), truncated}
  end

  def self.uint64_hi64(r0 : UInt64, r1 : UInt64) : {UInt64, Bool}
    shl = r0.leading_zeros_count
    if shl == 0
      truncated = r1 != 0
      {r0, truncated}
    else
      shr = 64 &- shl
      truncated = r1.unsafe_shl(shl) != 0
      {r0.unsafe_shl(shl) | r1.unsafe_shr(shr), truncated}
    end
  end

  def self.uint32_hi64(r0 : UInt32) : {UInt64, Bool}
    uint64_hi64(r0.to_u64!)
  end

  def self.uint32_hi64(r0 : UInt32, r1 : UInt32) : {UInt64, Bool}
    x0 = r0.to_u64!
    x1 = r1.to_u64!
    uint64_hi64(x0.unsafe_shl(32) | x1)
  end

  def self.uint32_hi64(r0 : UInt32, r1 : UInt32, r2 : UInt32) : {UInt64, Bool}
    x0 = r0.to_u64!
    x1 = r1.to_u64!
    x2 = r2.to_u64!
    uint64_hi64(x0, x1.unsafe_shl(32) | x2)
  end

  # add two small integers, checking for overflow.
  # we want an efficient operation.
  # NOTE(crystal): returns also *overflow* by value
  def self.scalar_add(x : Limb, y : Limb) : {Limb, Bool}
    z = x &+ y
    overflow = z < x
    {z, overflow}
  end

  # multiply two small integers, getting both the high and low bits.
  # NOTE(crystal): passes *carry* in and out by value
  def self.scalar_mul(x : Limb, y : Limb, carry : Limb) : {Limb, Limb}
    {% if Limb == UInt64 %}
      z = x.to_u128! &* y.to_u128! &+ carry
      carry = z.unsafe_shr(LIMB_BITS).to_u64!
      {z.to_u64!, carry}
    {% else %}
      z = x.to_u64! &* y.to_u64! &+ carry
      carry = z.unsafe_shr(LIMB_BITS).to_u32!
      {z.to_u32!, carry}
    {% end %}
  end

  # add scalar value to bigint starting from offset.
  # used in grade school multiplication
  def self.small_add_from(vec : Stackvec(Size)*, y : Limb, start : Int) : Bool forall Size
    index = start
    carry = y

    while carry != 0 && index < vec.value.size
      x, overflow = scalar_add(vec.value.unsafe_fetch(index), carry)
      vec.value.unsafe_put(index, x)
      carry = Limb.new!(overflow ? 1 : 0)
      index &+= 1
    end
    if carry != 0
      fastfloat_try vec.value.try_push(carry)
    end
    true
  end

  # add scalar value to bigint.
  def self.small_add(vec : Stackvec(Size)*, y : Limb) : Bool forall Size
    small_add_from(vec, y, 0)
  end

  # multiply bigint by scalar value.
  def self.small_mul(vec : Stackvec(Size)*, y : Limb) : Bool forall Size
    carry = Limb.zero
    i = 0
    while i < vec.value.size
      xi = vec.value.unsafe_fetch(i)
      z, carry = scalar_mul(xi, y, carry)
      vec.value.unsafe_put(i, z)
      i &+= 1
    end
    if carry != 0
      fastfloat_try vec.value.try_push(carry)
    end
    true
  end

  # add bigint to bigint starting from index.
  # used in grade school multiplication
  def self.large_add_from(x : Stackvec(Size)*, y : LimbSpan, start : Int) : Bool forall Size
    # the effective x buffer is from `xstart..x.len()`, so exit early
    # if we can't get that current range.
    if x.value.size < start || y.size > x.value.size &- start
      fastfloat_try x.value.try_resize((y.size &+ start).to_u16!, 0)
    end

    carry = false
    index = 0
    while index < y.size
      xi = x.value.unsafe_fetch(index &+ start)
      yi = y.unsafe_fetch(index)
      c2 = false
      xi, c1 = scalar_add(xi, yi)
      if carry
        xi, c2 = scalar_add(xi, 1)
      end
      x.value.unsafe_put(index &+ start, xi)
      carry = c1 || c2
      index &+= 1
    end

    # handle overflow
    if carry
      fastfloat_try small_add_from(x, 1, y.size &+ start)
    end
    true
  end

  # add bigint to bigint.
  def self.large_add_from(x : Stackvec(Size)*, y : LimbSpan) : Bool forall Size
    large_add_from(x, y, 0)
  end

  # grade-school multiplication algorithm
  def self.long_mul(x : Stackvec(Size)*, y : LimbSpan) : Bool forall Size
    xs = x.value.to_slice
    z = Stackvec(Size).new(xs)
    zs = z.to_slice

    if y.size != 0
      y0 = y.unsafe_fetch(0)
      fastfloat_try small_mul(x, y0)
      (1...y.size).each do |index|
        yi = y.unsafe_fetch(index)
        zi = Stackvec(Size).new
        if yi != 0
          # re-use the same buffer throughout
          zi.size = 0
          fastfloat_try zi.try_extend(zs)
          fastfloat_try small_mul(pointerof(zi), yi)
          zis = zi.to_slice
          fastfloat_try large_add_from(x, zis, index)
        end
      end
    end

    x.value.normalize
    true
  end

  # grade-school multiplication algorithm
  def self.large_mul(x : Stackvec(Size)*, y : LimbSpan) : Bool forall Size
    if y.size == 1
      fastfloat_try small_mul(x, y.unsafe_fetch(0))
    else
      fastfloat_try long_mul(x, y)
    end
    true
  end

  module Pow5Tables
    LARGE_STEP = 135_u32

    {% if compare_versions(Crystal::VERSION, "1.16.0") < 0 %}
      SMALL_POWER_OF_5 = [
        1_u64,
        5_u64,
        25_u64,
        125_u64,
        625_u64,
        3125_u64,
        15625_u64,
        78125_u64,
        390625_u64,
        1953125_u64,
        9765625_u64,
        48828125_u64,
        244140625_u64,
        1220703125_u64,
        6103515625_u64,
        30517578125_u64,
        152587890625_u64,
        762939453125_u64,
        3814697265625_u64,
        19073486328125_u64,
        95367431640625_u64,
        476837158203125_u64,
        2384185791015625_u64,
        11920928955078125_u64,
        59604644775390625_u64,
        298023223876953125_u64,
        1490116119384765625_u64,
        7450580596923828125_u64,
      ]

      {% if Limb == UInt64 %}
        LARGE_POWER_OF_5 = Slice[
          1414648277510068013_u64, 9180637584431281687_u64, 4539964771860779200_u64,
          10482974169319127550_u64, 198276706040285095_u64,
        ]
      {% else %}
        LARGE_POWER_OF_5 = Slice[
          4279965485_u32, 329373468_u32, 4020270615_u32, 2137533757_u32, 4287402176_u32,
          1057042919_u32, 1071430142_u32, 2440757623_u32, 381945767_u32, 46164893_u32,
        ]
      {% end %}
    {% else %}
      SMALL_POWER_OF_5 = Slice(UInt64).literal(
        1_u64,
        5_u64,
        25_u64,
        125_u64,
        625_u64,
        3125_u64,
        15625_u64,
        78125_u64,
        390625_u64,
        1953125_u64,
        9765625_u64,
        48828125_u64,
        244140625_u64,
        1220703125_u64,
        6103515625_u64,
        30517578125_u64,
        152587890625_u64,
        762939453125_u64,
        3814697265625_u64,
        19073486328125_u64,
        95367431640625_u64,
        476837158203125_u64,
        2384185791015625_u64,
        11920928955078125_u64,
        59604644775390625_u64,
        298023223876953125_u64,
        1490116119384765625_u64,
        7450580596923828125_u64,
      )

      {% if Limb == UInt64 %}
        LARGE_POWER_OF_5 = Slice(UInt64).literal(
          1414648277510068013_u64, 9180637584431281687_u64, 4539964771860779200_u64,
          10482974169319127550_u64, 198276706040285095_u64,
        )
      {% else %}
        LARGE_POWER_OF_5 = Slice(UInt32).literal(
          4279965485_u32, 329373468_u32, 4020270615_u32, 2137533757_u32, 4287402176_u32,
          1057042919_u32, 1071430142_u32, 2440757623_u32, 381945767_u32, 46164893_u32,
        )
      {% end %}
    {% end %}
  end

  # big integer type. implements a small subset of big integer
  # arithmetic, using simple algorithms since asymptotically
  # faster algorithms are slower for a small number of limbs.
  # all operations assume the big-integer is normalized.
  # NOTE(crystal): contrast with ::BigInt
  struct Bigint
    # storage of the limbs, in little-endian order.
    @vec = Stackvec(BIGINT_LIMBS).new
  end
end

require "./bigint/arithmetic"
require "./stackvec"
