class Foo(T)
  def initialize(@x = 1)
  end

  def x
    @x
  end
end

Foo(Int32).new.x &+ 1
