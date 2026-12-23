class Foo(*T)
end

def method(x : Foo(Int32, T)) forall T
  T
end

foo = Foo(Int32, String).new
method(foo)
