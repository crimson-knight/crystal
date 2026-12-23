require "prelude"

class Foo
  def initialize
    @x = "foo#{1}"
  end

  def x
    @x
  end
end

Foo.new.x
