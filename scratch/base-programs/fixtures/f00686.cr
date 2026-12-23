class Foo(T)
end

def foo(x : Foo)
  1
end

foo(Foo(Int32).new)
