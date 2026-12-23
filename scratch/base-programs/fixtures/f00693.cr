class Foo
end

class Bar < Foo
  def bar
    1
  end
end

def foo(x : Bar)
  x.bar
end

def foo(x)
  1.1
end

foo(nil || Foo.new || Bar.new)
