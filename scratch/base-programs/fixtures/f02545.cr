class Foo
end

class Bar < Foo
end

def foo(x : Foo.class)
  x
end

foo(Bar)
