abstract class Foo
end

class Bar < Foo
end

class Baz < Foo
end

def foo(x : Reference)
  1
end

def foo(x : Value)
  1.5
end

f = Bar.new || Baz.new || Reference.new || nil
foo(f)
