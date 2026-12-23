class Foo
  def initialize
    @x = 1
  end

  def x
    @x
  end
end

foo = Foo.new
pointerof(foo.@x).value = 123
foo.x
