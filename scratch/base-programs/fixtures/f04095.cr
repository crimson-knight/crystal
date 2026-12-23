struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end

  def x=(@x)
  end
end

def foo(f)
  f.x = 2
  f
end

f = Foo.new(1)

g = foo(f)
g.x
