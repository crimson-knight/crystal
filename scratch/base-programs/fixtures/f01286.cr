class Foo
  def initialize
    @x = 1
    @y = @x
  end

  def y
    @y
  end
end

Foo.new.y
