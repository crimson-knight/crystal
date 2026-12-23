class Foo
  @x : Int32

  def initialize(@x)
    @y = @x
  end

  def y
    @y
  end
end

Foo.new(1).y
