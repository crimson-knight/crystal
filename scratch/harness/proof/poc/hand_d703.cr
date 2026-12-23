# HAND translation of the integer math in FloatLimit::Digits at d703a97a4
# (float_limit.cr:117-123 and :135) into the subset the proof of concept
# (prove_bounds.cr) reads. The bounds are the inputs parse can be handed:
# any Int64 exponent text, digit counts up to a String's limit.

# parse: exponent = power (or Int64::MIN // 2 / MAX // 2 when too long),
# then `exponent -= fraction.size`, then `exponent += all.size - stripped.size`.
@[Bounds(power: -9223372036854775808..9223372036854775807, fraction_size: 0..2147483647, trailing_zeros: 0..2147483647)]
def parse_exponent(power : Int64, fraction_size : Int32, trailing_zeros : Int32) : Int64
  power - fraction_size + trailing_zeros
end

# at_least_one?: `@digits.size + @exponent >= 1`, an Int32 on the left.
@[Bounds(size: 1..2147483647, exponent: -9223372036854775808..9223372036854775807)]
def at_least_one(size : Int32, exponent : Int64) : Int32
  size + exponent
end
