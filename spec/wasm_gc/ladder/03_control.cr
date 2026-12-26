# crystal: strict
# Returns the factorial for the small inputs below.
def factorial(value : UInt8) : UInt8
  if value == 0_u8
    1_u8
  else
    value * factorial(value - 1_u8)
  end
end

index = 0_u8
while index <= 5_u8
  puts factorial(index)
  index += 1_u8
end
