# crystal: strict

module Float::FastFloat
  struct BinaryFormat_Float32
    def min_exponent_fast_path : Int32
      -10
    end

    def mantissa_explicit_bits : Int32
      23
    end

    def max_exponent_round_to_even : Int32
      10
    end

    def min_exponent_round_to_even : Int32
      -17
    end

    def minimum_exponent : Int32
      -127
    end

    def infinite_power : Int32
      0xFF
    end

    def sign_index : Int32
      31
    end

    def max_exponent_fast_path : Int32
      10
    end

    def max_mantissa_fast_path : UInt64
      0x1000000_u64
    end

    def max_mantissa_fast_path(power : Int64) : UInt64
      # caller is responsible to ensure that
      # power >= 0 && power <= 10
      MAX_MANTISSA.unsafe_fetch(power)
    end

    def exact_power_of_ten(power : Int64) : Float32
      POWERS_OF_TEN.unsafe_fetch(power)
    end

    def largest_power_of_ten : Int32
      38
    end

    def smallest_power_of_ten : Int32
      -64
    end

    def max_digits : Int32
      114
    end

    def exponent_mask : EquivUint
      0x7F800000_u32
    end

    def mantissa_mask : EquivUint
      0x007FFFFF_u32
    end

    def hidden_bit_mask : EquivUint
      0x00800000_u32
    end
  end
end
