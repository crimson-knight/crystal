module Moo(T)
  @x : T

  def x
    @x
  end
end

class Foo
  include Moo(Int32)

  def initialize(@x)
  end
end

foo = Foo.new(1)
foo.x
