class Foo
  def initialize
    @y = 2
    foo
    @x = 1
  end

  def foo
    @y
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
