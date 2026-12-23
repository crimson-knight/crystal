module Moo
  @x = 123

  def x
    @x
  end
end

class Foo(T)
  include Moo
end

Foo(Int32).new.x
