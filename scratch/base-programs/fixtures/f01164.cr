class Foo(T)
  @x : UInt8[T]

  def initialize(@x : UInt8[T])
  end

  def x
    @x
  end
end

z = uninitialized UInt8[3]
Foo(3).new(z).x
