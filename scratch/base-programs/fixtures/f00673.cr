class Foo
end

class Bar < Foo
end

def foo(x : Foo)
  1
end

def foo(x : Bar)
  1.5
end

foo(Foo.new)
