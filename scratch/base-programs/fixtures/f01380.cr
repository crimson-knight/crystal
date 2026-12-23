class Foo(T)
  @x : T

  def initialize(@x)
  end
end

Foo(Int32).new(1)
