require "prelude"

abstract class Base
end

class Gen(T) < Base
  def initialize(@x : T)
  end

  def x
    @x
  end
end

def foo(gen)
  gen.x
  gen.x
end

foo(Gen.new(1) || Gen.new(1.5))
foo(Gen.new(true) || Gen.new(1_u8))
foo(Gen.new("hello") || Gen.new('z')).as(String)
