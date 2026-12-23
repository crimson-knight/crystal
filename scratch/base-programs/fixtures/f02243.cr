class Foo(T)
end

def foo(x : Foo | Int32)
  x
end

foo(Foo(Int32).new || Foo(Float64).new)
