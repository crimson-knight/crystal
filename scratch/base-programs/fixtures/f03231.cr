class Foo
  def foo(x = self.bar)
    x &+ 1
  end

  def bar
    1
  end
end

f = Foo.new

f.foo(2) &+ f.foo
