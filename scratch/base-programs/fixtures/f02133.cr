abstract struct Foo
end

struct Bar < Foo
  @value = uninitialized Foo
end
