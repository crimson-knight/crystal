class Foo
  @x : Int32

  def initialize(@x = bar)
    yield 1, 2
  end

  def x
    @x
  end

  def bar
    1
  end
end

foo = Foo.new do |x, y|
end
foo.x
