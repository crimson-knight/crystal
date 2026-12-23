class Foo(T)
  def initialize
    @x = 1
  end
end

class Bar(T) < Foo(T)
  def initialize
    @y = 2
  end
end
