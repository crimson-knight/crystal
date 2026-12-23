class Foo
  def initialize
  end

  def x=(@x : Int32*?)
  end

  def x
    @x
  end
end

p = Pointer(Int32).malloc(1_u64)
p.value = 3

foo = Foo.new
foo.x = nil
foo.x = p
z = foo.x
if z
  p.value
else
  2
end
