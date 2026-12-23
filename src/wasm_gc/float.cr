# crystal: strict

# Writes the shortest decimal that rounds back to this binary32 value.
def puts(value : Float32) : Nil
  puts WasmFloatPrinter.format(value.to_f64, 23_u8, -126_i16)
end

# Writes the shortest decimal that rounds back to this binary64 value.
def puts(value : Float64) : Nil
  puts WasmFloatPrinter.format(value, 52_u8, -1022_i16)
end

# :nodoc:
# Formats the shortest round-tripping decimal using Dragon4 and integer
# distances to the two binary rounding boundaries.
private class WasmFloatPrinter
  # :nodoc:
  # Stores a nonnegative integer in up to 41 base-10^8 limbs. Even ten
  # times the largest denominator (4 * 2^1074) fits in that space.
  private class Natural
    BASE = 100_000_000_u32

    @limbs : Buffer(UInt32)
    @size : UInt8

    # Splits *value* into base-10^8 limbs, least significant first.
    def initialize(value : UInt64)
      @limbs = Buffer(UInt32).new(41_u32)
      @size = 0_u8
      while value > 0_u64
        @limbs[@size.to_u32] = value.unsafe_mod(100_000_000_u64).to_u32
        value = value.unsafe_div(100_000_000_u64)
        @size += 1_u8
      end
    end

    protected def size : UInt8
      @size
    end

    protected def limb(index : UInt8) : UInt32
      index < @size ? @limbs[index.to_u32] : 0_u32
    end

    # Returns -1, 0 or 1 when this integer is less than, equal to or greater
    # than *other*, respectively.
    def compare(other : Natural) : Int8
      return -1_i8 if @size < other.size
      return 1_i8 if @size > other.size
      index = @size
      while index > 0_u8
        index -= 1_u8
        left = @limbs[index.to_u32]
        right = other.limb(index)
        return -1_i8 if left < right
        return 1_i8 if left > right
      end
      0_i8
    end

    # Multiplies this integer in place by 2 or 10. Each limb product plus
    # carry fits in `UInt32`. Raises `OverflowError` on arithmetic overflow.
    def multiply(factor : UInt8) : Nil
      carry = 0_u32
      index = 0_u8
      while index < @size
        product = @limbs[index.to_u32] * factor.to_u32 + carry
        @limbs[index.to_u32] = product.unsafe_mod(BASE)
        carry = product.unsafe_div(BASE)
        index += 1_u8
      end
      if carry > 0_u32
        @limbs[@size.to_u32] = carry
        @size += 1_u8
      end
    end

    # Replaces this integer with *left* minus *right* for *left* >= *right*.
    # Reads low limbs first so the result can replace the minuend.
    def difference(left : Natural, right : Natural) : Nil
      borrow = 0_u32
      index = 0_u8
      while index < left.size
        value = left.limb(index) + BASE - right.limb(index) - borrow
        borrow = value < BASE ? 1_u32 : 0_u32
        @limbs[index.to_u32] = value.unsafe_mod(BASE)
        index += 1_u8
      end
      while index > 0_u8 && @limbs[index.to_u32 - 1_u32] == 0_u32
        index -= 1_u8
      end
      @size = index
    end
  end

  @digits : Buffer(UInt8)
  @length : UInt8
  @point : Int16
  @bytes : Buffer(UInt8)
  @size : UInt8

  # Allocates space for up to 17 decimal digits and 24 output bytes.
  def initialize
    @digits = Buffer(UInt8).new(17_u32)
    @length = 0_u8
    @point = 0_i16
    @bytes = Buffer(UInt8).new(24_u32)
    @size = 0_u8
  end

  # Returns the decimal string for *value* with *bits* fraction bits and
  # minimum normal binary exponent *minimum*. Uses the original spacing
  # of a binary32 value widened exactly to binary64.
  def self.format(value : Float64, bits : UInt8, minimum : Int16) : String
    return "NaN" if value != value
    if value == 0.0
      return 1.0 / value < 0.0 ? "-0.0" : "0.0"
    end
    negative = value < 0.0
    value = 0.0 - value if negative
    return negative ? "-Infinity" : "Infinity" if value == value * 2.0

    exponent = 0_i16
    while value >= 2.0
      value /= 2.0
      exponent += 1_i16
    end
    while value < 1.0 && exponent > minimum
      value *= 2.0
      exponent -= 1_i16
    end
    # Powers of two above the smallest normal have a closer predecessor.
    asymmetric = value == 1.0 && exponent > minimum
    mantissa = 0_u64
    remaining = bits + 1_u8
    while remaining > 0_u8
      mantissa *= 2_u64
      if value >= 1.0
        mantissa += 1_u64
        value -= 1.0
      end
      value *= 2.0
      remaining -= 1_u8
    end
    new.decimal(mantissa, exponent - bits.to_i16, asymmetric, negative)
  end

  protected def decimal(mantissa : UInt64, exponent : Int16, asymmetric : Bool, negative : Bool) : String
    even = mantissa.unsafe_mod(2_u64) == 0_u64
    remainder = Natural.new(mantissa * 4_u64)
    divisor = Natural.new(4_u64)
    lower = Natural.new(asymmetric ? 1_u64 : 2_u64)
    upper = Natural.new(2_u64)
    gap = Natural.new(0_u64)
    while exponent > 0_i16
      remainder.multiply(2_u8)
      lower.multiply(2_u8)
      upper.multiply(2_u8)
      exponent -= 1_i16
    end
    while exponent < 0_i16
      divisor.multiply(2_u8)
      exponent += 1_i16
    end
    while remainder.compare(divisor) >= 0_i8
      divisor.multiply(10_u8)
      @point += 1_i16
    end

    while true
      remainder.multiply(10_u8)
      lower.multiply(10_u8)
      upper.multiply(10_u8)
      digit = 0_u8
      while remainder.compare(divisor) >= 0_i8
        remainder.difference(remainder, divisor)
        digit += 1_u8
      end
      gap.difference(divisor, remainder)
      # A midpoint belongs to the even binary significand. If both decimal
      # candidates round back, choose the nearer one, breaking ties to even.
      limit = even ? 0_i8 : -1_i8
      down = remainder.compare(lower) <= limit
      up = gap.compare(upper) <= limit
      if down || up
        distance = remainder.compare(gap)
        if up && (!down || distance > 0_i8 || (distance == 0_i8 && digit.unsafe_mod(2_u8) == 1_u8))
          while digit == 9_u8 && @length > 0_u8
            @length -= 1_u8
            digit = @digits[@length.to_u32]
          end
          if digit == 9_u8
            digit = 0_u8
            @point += 1_i16
          end
          digit += 1_u8
        end
        append_digit(digit)
        break
      elsif digit == 0_u8 && @length == 0_u8
        @point -= 1_i16
      else
        append_digit(digit)
      end
    end
    emit(45_u8) if negative
    write_decimal
    String.from_buffer(@bytes, @size.to_u32)
  end

  private def append_digit(digit : UInt8) : Nil
    @digits[@length.to_u32] = digit
    @length += 1_u8
  end

  private def emit(byte : UInt8) : Nil
    @bytes[@size.to_u32] = byte
    @size += 1_u8
  end

  # Float::Printer uses fixed notation for point positions -3 through 15.
  private def write_decimal : Nil
    scientific = @point < -3_i16 || @point > 15_i16
    point = scientific ? 1_i16 : @point
    index = 0_u8
    if point <= 0_i16
      emit(48_u8)
    else
      while index.to_i16 < point
        emit(index < @length ? 48_u8 + @digits[index.to_u32] : 48_u8)
        index += 1_u8
      end
    end
    emit(46_u8)
    while point < 0_i16
      emit(48_u8)
      point += 1_i16
    end
    emit(48_u8) if index >= @length
    while index < @length
      emit(48_u8 + @digits[index.to_u32])
      index += 1_u8
    end
    return unless scientific
    emit(101_u8)
    exponent = @point - 1_i16
    emit(exponent < 0_i16 ? 45_u8 : 43_u8)
    exponent = 0_i16 - exponent if exponent < 0_i16
    emit(48_u8 + exponent.unsafe_div(100_i16).to_u8) if exponent >= 100_i16
    emit(48_u8 + exponent.unsafe_div(10_i16).unsafe_mod(10_i16).to_u8) if exponent >= 10_i16
    emit(48_u8 + exponent.unsafe_mod(10_i16).to_u8)
  end
end
