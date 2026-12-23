class Foo
  @x : Int32

  def initialize(@x = bar, &@block : ->)
  end

  def x
    @x
  end

  def bar
    1
  end
end

foo = Foo.new do
end
foo.x
