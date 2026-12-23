abstract class Foo
end

class Bar < Foo
  def foo
    1
  end
end

class Baz < Foo
  def foo
    'a'
  end
end

class Bag < Foo
end

def foo(x : Bar | Baz)
  x.foo
end

def foo(x)
  "hello"
end

f = Bar.new || Baz.new || Bag.new
foo(f)
