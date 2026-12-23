abstract class Foo
end

class Bar < Foo
end

class Baz < Foo
end

def foo(x : Bar | Baz)
  1
end

node = Bar.new || Baz.new
foo(node)
