class Foo(T)
  @x : T | Char

  def initialize(@x)
  end

  def x
    @x
  end
end

Foo(Int32).new(1).x
