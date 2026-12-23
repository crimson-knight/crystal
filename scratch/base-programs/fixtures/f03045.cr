module Moo(T)
  @x = 123

  def x
    @x
  end
end

class Foo(T)
  include Moo(T)
end

Foo(Int32).new.x
