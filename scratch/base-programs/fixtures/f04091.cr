struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end

  def x=(@x)
  end
end

f = Foo.new(1)

g = f
g.x = 2

g.x
