class Foo
  def foo
    self.bar
  end

  def bar
    1
  end
end

class Bar < Foo
  def foo
    super
  end

  def bar
    2
  end
end

b = Foo.new || Bar.new
b.foo
