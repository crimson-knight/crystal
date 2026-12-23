class Foo
end

p = Pointer(Foo.class).malloc(1_u64)

class Bar < Foo
  p.value = self
end
