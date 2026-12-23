class Foo(T, U, *V)
end

def method(x : Foo(A)) forall A
end

foo = Foo(Int32, String).new
method(foo)
