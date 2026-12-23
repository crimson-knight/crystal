class Foo
  @x : Int32

  def initialize
    @x = 1
  end

  def x
    @x
  end
end

class Bar < Foo
end

class Baz < Bar
  def initialize(x)
    super()
  end
end

Baz.new(10).x
