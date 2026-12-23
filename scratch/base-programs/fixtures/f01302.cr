class Foo
  def initialize
  end

  def []=(k, v)
  end
end

class Bar(T)
  def initialize
    @x = Foo{1 => 2}
  end

  def x
    @x
  end
end

Bar(Int32).new.x
