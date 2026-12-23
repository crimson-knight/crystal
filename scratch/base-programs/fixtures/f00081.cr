class Foo(T)
  def initialize(x : T)
    @x = x
  end

  def x
    @x
  end
end

alias Num = Int32 | Float64

f = Foo(Num).new(1)
g = Foo(Num).new(1.5)
1
