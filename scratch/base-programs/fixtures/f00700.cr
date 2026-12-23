class Foo(T)
end

def foo(x : Foo(Int32))
end

foo Foo(Int32 | Float64).new
