require "prelude"

class Foo
  def initialize
    @x = Pointer.malloc(10, 1_u8)
  end

  def x
    @x
  end
end

Foo.new.x
