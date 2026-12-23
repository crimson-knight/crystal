module Moo
  @x = 1

  def x
    @x
  end
end

class Foo
  include Moo
end

Foo.new.x
