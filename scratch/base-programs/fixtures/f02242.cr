class Foo(T)
end

def foo(x : Foo.class)
  1
end

foo Foo(Int32)
