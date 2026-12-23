class Foo
  def initialize
    @x, @y = 1, 'a'
  end

  def x
    @x
  end

  def y
    @y
  end
end

{Foo.new.x, Foo.new.y}
