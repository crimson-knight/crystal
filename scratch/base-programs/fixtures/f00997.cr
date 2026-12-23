class Foo(T)
end

class Bar(T) < Foo(T)
end

def foo(x : Foo(T)) forall T
  T
end

foo Bar(Int32).new
