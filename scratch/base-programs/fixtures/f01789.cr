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
end

Foo.new.x
