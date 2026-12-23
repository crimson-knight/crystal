class Foo
  def initialize
  end

  def <<(v)
  end
end

class Bar(T)
  def initialize
    @x = Foo{1, 2, 3}
  end

  def x
    @x
  end
end

Bar(Int32).new.x
