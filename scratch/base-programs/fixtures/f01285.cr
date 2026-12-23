def some
  {1, 2}
end

class Foo
  @x : Int32
  @y : Int32

  def initialize
    @x, @y = some
  end

  def x
    @x
  end

  def y
    @y
  end
end

foo = Foo.new
foo.x + foo.y
