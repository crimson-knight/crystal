class Foo
  @x : Int32
  @y : Int32

  def initialize
    @x = @y = 1
  end

  def y
    @y
  end
end

Foo.new.y
