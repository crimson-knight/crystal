@[TargetFeature("+bmi2,+adx")]
def wide_multiply(value : UInt64) : UInt64
  value &* value
end

wide_multiply(3_u64)
