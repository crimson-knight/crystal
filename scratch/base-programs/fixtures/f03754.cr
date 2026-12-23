class Foo
  def initialize(*, y = 22)
    @y = y
  end

  def y
    @y
  end
end

v1 = Foo.new.y
v2 = Foo.new(y: 20).y
v1 &+ v2
