class Foo
  @x : Int32

  def initialize(@x = bar)
    yield 10, 12
  end

  def x
    @x
  end

  def bar
    20
  end
end

total = 0
foo = Foo.new do |a, b|
  total &+= a
  total &+= b
end
total &+= foo.x
total
