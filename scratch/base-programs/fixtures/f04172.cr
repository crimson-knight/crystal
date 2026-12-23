class Foo
  def initialize
    @x = 1
  end
end

class Bar < Foo
  def initialize
    @x = uninitialized Int32
    @x = 1
    @y = 2
  end

  def x
    @x
  end

  def y
    @y
  end
end

bar = Bar.new
bar.x &+ bar.y
