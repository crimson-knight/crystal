class Foo(T)
end

def foo(x : Foo(T), y : Foo(T)) forall T
  y
end

foo(Foo(1).new, Foo(1).new)
