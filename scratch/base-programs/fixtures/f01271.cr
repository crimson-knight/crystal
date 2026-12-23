module Moo(T)
  @x : T

  def initialize(@x)
  end

  def x
    @x
  end
end

class Foo
  include Moo(Int32)

  def initialize(x)
    super(x)
  end
end

Foo.new(10).x
