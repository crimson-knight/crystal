module Bar(T)
end

class Foo
  include Bar(Int32)
end

def foo(x : Bar(Int32))
  1
end

foo(Foo.new)
