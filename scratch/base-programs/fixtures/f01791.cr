module Moo
  @x : Int32

  def initialize(@x)
  end

  def moo
    @x = false
  end
end

module Moo2
  include Moo
end

class Foo
  include Moo2

  def initialize
    super(1)
    @x = 1
  end
end

Foo.new.moo
