class Foo
  @x : Int32

  def initialize(@x = bar, &@block : -> Int32)
  end

  def x
    @x
  end

  def bar
    22
  end

  def block
    @block
  end
end

foo = Foo.new do
  20
end
foo.x &+ foo.block.call
