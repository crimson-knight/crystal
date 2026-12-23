module Moo
  def foo
    @x = 1
  end
end

class Foo
  include Moo

  @x : Int32 | Float64

  def initialize
    @x = 1.5
  end

  def x
    @x
  end
end

Foo.new.x
