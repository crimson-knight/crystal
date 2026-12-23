class Foo
  def foo(other)
    1
  end
end

class Bar < Foo
  def foo(other : Bar)
    1.5
  end
end

f = Foo.new || Bar.new
x = f.foo(f)
