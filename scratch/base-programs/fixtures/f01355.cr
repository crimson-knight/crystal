module Moo
  @x = 1 + 2

  def x
    @x
  end
end

class Foo
  include Moo
end

Foo.new.x
