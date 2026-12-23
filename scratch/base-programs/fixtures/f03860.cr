def foo(x : Pointer)
  x.value
end

def foo(x : Nil)
  0
end

p = Pointer(Int32).malloc(1_u64)
p.value = 3
a = 1 == 1 ? nil : p
foo(a)
