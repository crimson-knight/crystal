module Bar(T)
end

class Foo(T)
  include Bar(T)
end

def foo(x : Bar(T)) forall T
  T
end

foo(Foo(Int32).new)
