class Foo(T)
  @x : T

  def initialize(@x : T)
  end

  def x
    @x
  end
end

Foo.new(1).x
