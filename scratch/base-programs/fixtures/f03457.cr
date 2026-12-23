class Foo
  def initialize(x : Int32)
    @x = x
  end

  def x
    @x
  end
end

class Bar
  def initialize(x : Int32)
    @x = x
  end

  def x
    @x
  end
end

a = 1
a = Foo.new(2)
a = Bar.new(3)

if a.is_a?(Reference)
  a.x
else
  0
end
