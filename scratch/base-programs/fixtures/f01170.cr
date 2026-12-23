module Moo
  @x : Int32

  def initialize
    a = 1
    @x = a
  end

  def x
    @x
  end
end

class Foo(T)
  include Moo
end

Foo(Float64).new.x
