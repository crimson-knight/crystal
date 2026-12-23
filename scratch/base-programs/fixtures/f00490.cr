class Foo(T)
  def initialize(@x : T)
  end

  def x
    @x
  end
end

foo1 = Foo(Bool).new(true)
foo2 = Foo.new(1)
foo2.x
