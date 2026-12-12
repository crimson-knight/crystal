# crystal: strict

module Float::FastFloat
  struct BinaryFormat_Float64
    def min_exponent_fast_path : Int32
      -22
    end

    def mantissa_explicit_bits : Int32
      52
    end

    def max_exponent_round_to_even : Int32
      23
    end

    def min_exponent_round_to_even : Int32
      -4
    end

    def minimum_exponent : Int32
      -1023
    end

    def infinite_power : Int32
      0x7FF
    end

    def sign_index : Int32
      63
    end

    def max_exponent_fast_path : Int32
      22
    end

    def max_mantissa_fast_path : UInt64
      0x20000000000000_u64
    end

    def max_mantissa_fast_path(power : Int64) : UInt64
      # caller is responsible to ensure that
      # power >= 0 && power <= 22
      MAX_MANTISSA.unsafe_fetch(power)
    end

    def exact_power_of_ten(power : Int64) : Float64
      POWERS_OF_TEN.unsafe_fetch(power)
    end

    def largest_power_of_ten : Int32
      308
    end

    def smallest_power_of_ten : Int32
      -342
    end

    def max_digits : Int32
      769
    end

    def exponent_mask : EquivUint
      0x7FF0000000000000_u64
    end

    def mantissa_mask : EquivUint
      0x000FFFFFFFFFFFFF_u64
    end

    def hidden_bit_mask : EquivUint
      0x0010000000000000_u64
    end
  end
end
