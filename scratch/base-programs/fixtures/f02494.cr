class Foo(U)
  def initialize
    @x = uninitialized U
  end

  def x
    @x
  end
end

Foo(Int32.class).new.x
