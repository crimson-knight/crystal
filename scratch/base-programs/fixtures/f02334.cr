class Foo(A)
end

def method(x : Foo(T, U, *V)) forall T, U, V
end

foo = Foo(Int32).new
method(foo)
