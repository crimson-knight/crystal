class Foo(T)
  def initialize(@x : Int32)
  end
end

class Bar(T) < Foo(T)
  def x
    @x
  end
end

Bar(Int32).new(42).x
