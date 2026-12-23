class Foo
  @x : Int32
  @y : Int32

  def initialize(*args)
    @x, @y = args
  end

  def x
    @x
  end

  def y
    @y
  end
end

foo = Foo.new 1, 2
foo.x &+ foo.y
