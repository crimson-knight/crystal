class Foo(K, V)
  def initialize
  end

  def []=(k, v)
  end
end

class Bar
  def initialize
    @x = Foo{1 => "foo"}
  end

  def x
    @x
  end
end

Bar.new.x
