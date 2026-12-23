class Bar
end

class Foo(T)
  def initialize
    @x = T.new
  end

  def x
    @x
  end
end

Foo(Bar).new.x
