class Foo(T)
end

f = Foo(Int32).new(1)

class Foo(T)
  @x : T

  def initialize(@x : T)
  end
end

f
