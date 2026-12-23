class Foo(T)
  @x : T

  def initialize(@x : T)
  end

  def x
    @x
  end
end

Foo(3).new(3).x
