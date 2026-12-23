require "prelude"

class Foo
  def initialize
    @x = Pointer(Int32).null
  end

  def x
    @x
  end
end

Foo.new.x
