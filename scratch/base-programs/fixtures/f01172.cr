module Moo(T)
  @x : T

  def x
    @x
  end
end

class Foo(T)
  include Moo(T)

  def initialize
    a = 1
    @x = a
  end
end

Foo(Int32).new.x
