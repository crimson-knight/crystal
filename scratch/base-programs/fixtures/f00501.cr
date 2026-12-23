class Foo
  def initialize(x, y)
    initialize(x)
  end

  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

foo = Foo.new(1, 2)
foo.x
