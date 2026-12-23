module Moo
  @x : Int32

  def initialize
    x = 1
    @x = x
  end

  def x
    @x
  end
end

module Moo2
  include Moo
end

class Foo
  include Moo2
end

Foo.new.x
