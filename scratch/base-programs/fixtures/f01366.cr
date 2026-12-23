class Foo(T)
  def initialize(x : Int32)
    a = 1
    @x = a.as(typeof(x))
  end

  def x
    @x
  end
end

Foo(Float64).new(1).x
