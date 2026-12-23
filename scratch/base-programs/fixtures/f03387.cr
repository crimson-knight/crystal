class Foo(T)
  def initialize(@x : T)
  end

  def x
    @x &+ 1
  end
end

class Bar < Foo(Int32)
end

Bar.new(1).x
