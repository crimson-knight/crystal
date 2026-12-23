class Container
  def initialize(other : Container, x)
    initialize(other)
    @foo = "x"
  end

  def initialize(other : Container)
    @foo = other.foo
  end

  def initialize(@foo : String, bar)
  end

  def foo
    @foo
  end
end

container = Container.new("foo", nil)
Container.new(container, "foo2")
