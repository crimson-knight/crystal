class Foo(T)
  @x : T, T -> Int32

  def initialize(@x : T, T -> Int32)
  end

  def x
    @x
  end
end

Foo(Char).new(->(x : Char, y : Char) { 1 }).x
