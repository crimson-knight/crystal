module Moo
  def initialize
    @x = 1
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
