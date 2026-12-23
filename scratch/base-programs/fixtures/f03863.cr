def foo(x)
  x.value.value
end

p = Pointer(Pointer(Int32)).malloc(1_u64)
p.value = Pointer(Int32).malloc(1_u64)
p.value.value = 1
foo p
