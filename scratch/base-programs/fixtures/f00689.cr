class Foo; end
class Bar < Foo ;end

def foo(x : Foo | Bar)
  1.1
end

def foo(x : Foo)
  1
end

foo(Foo.new || Bar.new)
