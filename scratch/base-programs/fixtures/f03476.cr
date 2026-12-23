class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

foo = Foo.new(1)
x = foo.x
if x.is_a?(Int32)
  z = x &+ 1
else
  z = x.foo_bar
end

z
