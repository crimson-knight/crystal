require "prelude"

class Foo
  def each
    yield 1
    yield 2
    yield 3
  end
end

class Bar
  @bar = 0

  def <<(value)
    @bar = @bar &* 10 &+ value
  end

  def bar
    @bar
  end
end

x = Foo.new
y = Bar{*x}
y.bar
