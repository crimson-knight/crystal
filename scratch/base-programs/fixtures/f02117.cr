class Foo
end

class Bar < Foo
end

def foo(x)
  Foo.new
end

->foo(Foo)
