class Foo(T)
end

def foo(x : Foo(Int32).class)
  1
end

foo Foo(Int32)
