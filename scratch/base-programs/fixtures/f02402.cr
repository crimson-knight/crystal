module Moo
  SIZE = 3
end

class Foo
  @x : StaticArray(Char, Moo::SIZE)

  def initialize(@x)
  end

  def x
    @x
  end
end

Foo.new(StaticArray(Char, Moo::SIZE).new).x
