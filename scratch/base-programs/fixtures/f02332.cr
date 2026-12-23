class Foo(T, U, *V)
end

def method(x : Foo(Int32))
end

foo = Foo(Int32, String).new
method(foo)
