module Moo
  @x : Int32

  def initialize(@x)
  end

  def moo
    @x = false
  end
end

class Foo
  include Moo

  def initialize
    super(1)
    @x = 1
  end
end

Foo.new.moo
