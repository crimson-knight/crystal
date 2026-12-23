class Foo(T)
  def initialize
  end

  def <<(v)
  end
end

class Bar
  def initialize
    @x = Foo{1, 2, 3}
  end

  def x
    @x
  end
end

Bar.new.x
