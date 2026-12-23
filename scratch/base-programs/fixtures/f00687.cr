class Foo(T)
end

alias FooAlias = Foo

def foo(x : FooAlias(T)) forall T
  1
end

foo(Foo(Int32).new)
