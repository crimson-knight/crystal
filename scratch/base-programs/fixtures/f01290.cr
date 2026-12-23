class Foo
  def initialize(@x)
  end

  def x
    @x
  end
end

class Bar < Foo
  def initialize(x)
    super
    @x = x
  end
end

point = Bar.new(1)
Foo.new(1).x
