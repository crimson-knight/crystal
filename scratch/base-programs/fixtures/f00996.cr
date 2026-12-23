class Foo(T)
end

class Bar < Foo(Int32)
end

def foo(x : Foo(T)) forall T
  T
end

foo Bar.new
