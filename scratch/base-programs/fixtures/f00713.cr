class Foo(A, B)
end

def foo(x : Foo(Int32))
end

foo Foo(Int32, Int32).new
