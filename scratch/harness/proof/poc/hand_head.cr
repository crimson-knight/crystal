# HAND translation of the integer math in FloatLimit::Digits at b558f5496
# (float_limit.cr:120-125 and :139) into the subset the proof of concept
# (prove_bounds.cr) reads.

# parse: the exponent is clamped to a quarter of Int64, then
# `exponent -= fraction.size`, then `exponent += all.size - stripped.size`.
@[Bounds(power: -9223372036854775808..9223372036854775807, fraction_size: 0..2147483647, trailing_zeros: 0..2147483647)]
def parse_exponent(power : Int64, fraction_size : Int32, trailing_zeros : Int32) : Int64
  { {power, -2305843009213693952}.max, 2305843009213693951 }.min - fraction_size + trailing_zeros
end

# at_least_one?: `@digits.size.to_i64 + @exponent >= 1`, with the exponent
# parse can produce (clamp, minus at most Int32::MAX, plus at most Int32::MAX).
@[Bounds(size: 1..2147483647, exponent: -2305843011361177599..2305843011361177598)]
def at_least_one(size : Int32, exponent : Int64) : Int64
  size.to_i64 + exponent
end
