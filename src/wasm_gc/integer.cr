# crystal: strict

# Use same-width operands for the native truncating instructions. A nonzero
# remainder of the wrong sign needs one step toward negative infinity.
{% for row in [
                {Int8, -128_i8, 127_i8, 0_i8, 1_i8, -1_i8},
                {Int16, -32768_i16, 32767_i16, 0_i16, 1_i16, -1_i16},
                {Int32, -2147483648, 2147483647, 0, 1, -1},
                {Int64, -9223372036854775808_i64, 9223372036854775807_i64, 0_i64, 1_i64, -1_i64},
                {UInt8, 0_u8, 255_u8, 0_u8, 1_u8, nil},
                {UInt16, 0_u16, 65535_u16, 0_u16, 1_u16, nil},
                {UInt32, 0_u32, 4294967295_u32, 0_u32, 1_u32, nil},
                {UInt64, 0_u64, 18446744073709551615_u64, 0_u64, 1_u64, nil},
              ] %}
  {% type, minimum, maximum, zero, one, negative_one = row %}
  struct ::{{type}}
    MIN = {{minimum}}
    MAX = {{maximum}}

    # Returns the remainder with the sign of the divisor.
    def %(other : {{type}}) : {{type}}
      raise DivisionByZeroError.new("Division by 0") if other == {{zero}}
      remainder = unsafe_mod(other)
      {% if negative_one %}
        if remainder != {{zero}} && (remainder < {{zero}}) != (other < {{zero}})
          return remainder + other
        end
      {% end %}
      remainder
    end

    # Returns the quotient rounded toward negative infinity.
    def //(other : {{type}}) : {{type}}
      raise DivisionByZeroError.new("Division by 0") if other == {{zero}}
      {% if negative_one %}
        if self == MIN && other == {{negative_one}}
          raise ArgumentError.new("Overflow: {{type}}::MIN / -1")
        end
      {% end %}
      quotient = unsafe_div(other)
      {% if negative_one %}
        remainder = unsafe_mod(other)
        if remainder != {{zero}} && (remainder < {{zero}}) != (other < {{zero}})
          return quotient - {{one}}
        end
      {% end %}
      quotient
    end
  end
{% end %}
