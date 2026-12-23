class Bar
end

class Foo(T)
  def initialize
    @x = T.new
    @x = 1
  end

  def x
    @x
  end
end

Foo(Bar).new.x
