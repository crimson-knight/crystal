class Bar
end

class Foo(T)
  @x : T

  def initialize(@x)
    @y = @x
  end

  def y
    @y
  end
end

Foo(Bar).new(Bar.new).y
