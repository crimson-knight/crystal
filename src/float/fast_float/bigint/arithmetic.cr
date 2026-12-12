# crystal: strict

module Float::FastFloat
  struct Bigint
    def initialize
    end

    def initialize(value : UInt64)
      {% if Limb == UInt64 %}
        @vec.push_unchecked(value)
      {% else %}
        @vec.push_unchecked(value.to_u32!)
        @vec.push_unchecked(value.unsafe_shr(32).to_u32!)
      {% end %}
      @vec.normalize
    end

    # get the high 64 bits from the vector, and if bits were truncated.
    # this is to get the significant digits for the float.
    # NOTE(crystal): returns also *truncated* by value
    def hi64 : {UInt64, Bool}
      {% if Limb == UInt64 %}
        if @vec.empty?
          FastFloat.empty_hi64
        elsif @vec.size == 1
          FastFloat.uint64_hi64(@vec.rindex(0))
        else
          result, truncated = FastFloat.uint64_hi64(@vec.rindex(0), @vec.rindex(1))
          truncated ||= @vec.nonzero?(2)
          {result, truncated}
        end
      {% else %}
        if @vec.empty?
          FastFloat.empty_hi64
        elsif @vec.size == 1
          FastFloat.uint32_hi64(@vec.rindex(0))
        elsif @vec.size == 2
          FastFloat.uint32_hi64(@vec.rindex(0), @vec.rindex(1))
        else
          result, truncated = FastFloat.uint32_hi64(@vec.rindex(0), @vec.rindex(1), @vec.rindex(2))
          truncated ||= @vec.nonzero?(3)
          {result, truncated}
        end
      {% end %}
    end

    # compare two big integers, returning the large value.
    # assumes both are normalized. if the return value is
    # negative, other is larger, if the return value is
    # positive, this is larger, otherwise they are equal.
    # the limbs are stored in little-endian order, so we
    # must compare the limbs in ever order.
    def compare(other : Bigint*) : Int32
      if @vec.size > other.value.@vec.size
        1
      elsif @vec.size < other.value.@vec.size
        -1
      else
        index = @vec.size
        while index > 0
          xi = @vec.unsafe_fetch(index &- 1)
          yi = other.value.@vec.unsafe_fetch(index &- 1)
          if xi > yi
            return 1
          elsif xi < yi
            return -1
          end
          index &-= 1
        end
        0
      end
    end

    # shift left each limb n bits, carrying over to the new limb
    # returns true if we were able to shift all the digits.
    def shl_bits(n : Int) : Bool
      # Internally, for each item, we shift left by n, and add the previous
      # right shifted limb-bits.
      # For example, we transform (for u8) shifted left 2, to:
      #      b10100100 b01000010
      #      b10 b10010001 b00001000
      shl = n
      shr = LIMB_BITS &- n
      prev = Limb.zero
      index = 0
      while index < @vec.size
        xi = @vec.unsafe_fetch(index)
        @vec.unsafe_put(index, xi.unsafe_shl(shl) | prev.unsafe_shr(shr))
        prev = xi
        index &+= 1
      end

      carry = prev.unsafe_shr(shr)
      if carry != 0
        return @vec.try_push(carry)
      end
      true
    end

    # move the limbs left by `n` limbs.
    def shl_limbs(n : Int) : Bool
      if n &+ @vec.size > @vec.capacity
        false
      elsif !@vec.empty?
        # move limbs
        dst = @vec.to_unsafe + n
        src = @vec.to_unsafe
        src.move_to(dst, @vec.size)
        # fill in empty limbs
        first = @vec.to_unsafe
        n.times { |i| first[i] = 0 }
        @vec.size = (@vec.size &+ n).to_u16!
        true
      else
        true
      end
    end

    # move the limbs left by `n` bits.
    def shl(n : Int) : Bool
      rem = n.unsafe_mod(LIMB_BITS)
      div = n.unsafe_div(LIMB_BITS)
      if rem != 0
        FastFloat.fastfloat_try shl_bits(rem)
      end
      if div != 0
        FastFloat.fastfloat_try shl_limbs(div)
      end
      true
    end

    # get the number of leading zeros in the bigint.
    def ctlz : Int32
      if @vec.empty?
        0
      else
        @vec.rindex(0).leading_zeros_count.to_i32!
      end
    end

    # get the number of bits in the bigint.
    def bit_length : Int32
      lz = ctlz
      (LIMB_BITS &* @vec.size &- lz).to_i32!
    end

    def mul(y : Limb) : Bool
      FastFloat.small_mul(pointerof(@vec), y)
    end

    def add(y : Limb) : Bool
      FastFloat.small_add(pointerof(@vec), y)
    end

    # multiply as if by 2 raised to a power.
    def pow2(exp : UInt32) : Bool
      shl(exp)
    end

    # multiply as if by 5 raised to a power.
    def pow5(exp : UInt32) : Bool
      # multiply by a power of 5
      large = Pow5Tables::LARGE_POWER_OF_5
      while exp >= Pow5Tables::LARGE_STEP
        FastFloat.fastfloat_try FastFloat.large_mul(pointerof(@vec), large)
        exp &-= Pow5Tables::LARGE_STEP
      end
      small_step = {{ Limb == UInt64 ? 27_u32 : 13_u32 }}
      max_native = {{ Limb == UInt64 ? 7450580596923828125_u64 : 1220703125_u32 }}
      while exp >= small_step
        FastFloat.fastfloat_try FastFloat.small_mul(pointerof(@vec), max_native)
        exp &-= small_step
      end
      if exp != 0
        FastFloat.fastfloat_try FastFloat.small_mul(pointerof(@vec), Limb.new!(Pow5Tables::SMALL_POWER_OF_5.unsafe_fetch(exp)))
      end

      true
    end

    # multiply as if by 10 raised to a power.
    def pow10(exp : UInt32) : Bool
      FastFloat.fastfloat_try pow5(exp)
      pow2(exp)
    end
  end
end
