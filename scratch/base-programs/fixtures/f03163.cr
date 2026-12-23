require "prelude"

class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

CONST = begin
      f = Foo.new(1)
      f
    end

def foo
  CONST.x
end

foo
