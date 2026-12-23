class Foo
  def initialize
    @x = 1
    foo
    @x = 1
  end

  def foo
    @x
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
