require "prelude"

class Foo(T)
  def initialize
    @x = Pointer(T).null
  end

  def x
    @x
  end
end

Foo(Int32).new.x
