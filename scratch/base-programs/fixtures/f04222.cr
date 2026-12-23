class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Bar < Foo
end

y = (Foo || Bar).new(1)
y = (Foo || Bar).new(1)
y.x
