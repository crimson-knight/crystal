if 1 == 1
  ptr = Pointer(Int32).new(0_u64)
else
  ptr = 10
end
ptr ? 20 : 30
