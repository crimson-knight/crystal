class Foo
  def initialize
    @x = 1.5
  end

  def x
    @x
  end
end

class Bar(T) < Foo
  def initialize(@y : T)
    super()
  end

  def y
    @y
  end
end

class Baz < Bar(Int32)
  def initialize(y, @z : Char)
    super(y)
  end

  def z
    @z
  end
end

baz = Baz.new(1, 'a')
baz.y
