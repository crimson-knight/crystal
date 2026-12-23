class Foo
  def initialize
    foo
    @x = 1
  end

  def foo
    bar
  end

  def bar
    foo
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
