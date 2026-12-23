class Foo
  def foo
    self.bar
  end

  def bar
    1
  end
end

class Bar < Foo
end

f = Foo.new || Bar.new
f.foo
