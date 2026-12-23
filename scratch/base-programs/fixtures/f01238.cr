lib LibFoo
  struct Bar
    x : Int32
  end

  fun foo : Bar
end

class Foo(T)
  def initialize
    @x = LibFoo.foo
  end

  def x
    @x
  end
end

Foo(Float64).new.x
