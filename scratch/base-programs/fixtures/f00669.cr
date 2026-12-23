class Foo
end

class Bar
end

def foo(x : Foo)
  2.5
end

def foo(x : Bar)
  1
end

foo(Foo.new)
