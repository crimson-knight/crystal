abstract class Foo
end

class Bar < Foo
end

class Baz < Foo
end

def foo(x : Foo)
  2
end

def foo(x : Bar | Baz)
  1
end

node = Baz.new || Bar.new
foo(node)
