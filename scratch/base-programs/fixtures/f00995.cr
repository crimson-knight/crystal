class Foo(T)
end

class Bar < Foo(Int32)
end

def foo(x : Foo)
  x
end

foo Bar.new
