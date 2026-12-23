p = Pointer(Int32).malloc(1_u64)
p.value = 3
a = 1 == 1 ? nil : p
if a
  a.value
else
  4
end
