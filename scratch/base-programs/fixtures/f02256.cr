X = 1

class Foo(T)
end

def foo(x : Foo(X))
end

foo(Foo(2).new)
