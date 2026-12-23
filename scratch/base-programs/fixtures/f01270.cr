module Moo
  @x : Int32

  def initialize
    @x = 1
  end

  def x
    @x
  end
end

class Foo
  include Moo

  def initialize(x)
    super()
  end
end

Foo.new(10).x
