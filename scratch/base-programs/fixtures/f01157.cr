class Foo(T)
  @x : Int32

  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

Foo(Char).new(1).x
