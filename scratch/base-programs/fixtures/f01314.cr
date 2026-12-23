require "prelude"

class Foo(T)
  def initialize
    @x = Pointer.malloc(10, 1_u8)
  end

  def x
    @x
  end
end

Foo(Int32).new.x
