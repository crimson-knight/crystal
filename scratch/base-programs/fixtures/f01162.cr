class Foo(T)
  @x : T.class

  def initialize(@x : T.class)
  end

  def x
    @x
  end
end

Foo(Int32).new(Int32).x
