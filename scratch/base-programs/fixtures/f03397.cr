class Foo(T)
  @x = 10

  def x
    @x
  end
end

class Bar(T) < Foo(T)
  @y = 32

  def y
    @y
  end
end

class Baz < Bar(Int32)
end

baz = Baz.new
baz.x &+ baz.y
