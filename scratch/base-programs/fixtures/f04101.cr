struct Foo
  def initialize(@x)
  end

  def foo
    @x = 2
    yield 1
    self
  end

  def x
    @x
  end
end

f = Foo.new(1)
g = f.foo { }
g.x
