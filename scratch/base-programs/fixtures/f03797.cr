class Foo
  @x : Int32

  def initialize(@x = bar, @y = 2)
  end

  def x
    @x
  end

  def y
    @y
  end

  def bar
    20
  end
end

foo = Foo.new(y: 22)
foo.x &+ foo.y
