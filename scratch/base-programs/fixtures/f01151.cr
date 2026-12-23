class Foo
  @x : Int32
  @x : Int32 | Float64

  def initialize
    x = 1
    @x = x
  end

  def x
    @x
  end
end

Foo.new.x
