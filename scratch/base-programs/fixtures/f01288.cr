class Bar
end

class Foo(T)
  def initialize
    @x = T.new
    @y = @x
  end

  def y
    @y
  end
end

Foo(Bar).new.y
