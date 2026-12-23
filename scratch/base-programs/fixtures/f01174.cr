module Moo
  @x : Int32

  def initialize(@x)
  end

  def x
    @x
  end
end

module Moo2(T)
  include Moo
end

class Foo(T)
  include Moo2(T)

  def initialize
    super(1)
    a = 1
    @x = a
  end
end

Foo(Float64).new.x
