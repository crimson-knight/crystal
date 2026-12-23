class Foo
  def initialize
    foo
    @x = 1
  end

  def foo
    bar
  end

  def bar
    x = 1 || 1.5
    baz(x)
  end

  def baz(x : Int32)
    @x
  end

  def baz(x : Float64)
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
