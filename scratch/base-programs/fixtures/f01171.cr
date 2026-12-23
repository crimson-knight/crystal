class Foo(T)
  @x : T

  def initialize(@x)
  end

  def x
    @x
  end
end

class Bar(T) < Foo(T)
end

Bar(Int32).new(1).x
