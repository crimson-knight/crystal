class Foo
end

class Bar < Foo
  def foo
    2
  end
end

class Baz < Foo
  def foo
    3
  end
end

def x(f : Bar | Baz)
  f.foo
end

def x(f)
  0
end

f = Baz.new || Bar.new
x(f)
