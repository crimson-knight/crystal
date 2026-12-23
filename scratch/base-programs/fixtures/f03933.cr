class Foo
  def initialize
  end

  def x=(@x : (-> Int32)?)
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x = nil
foo.x = -> { 1 }
z = foo.x
if z
  z.call
else
  2
end
