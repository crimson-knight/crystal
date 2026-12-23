module Bar(T)
end

class Foo
  include Bar(Int32)
end

def foo(x : Bar(T)) forall T
  T
end

foo(Foo.new)
