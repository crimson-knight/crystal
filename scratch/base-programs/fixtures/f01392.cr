module Moo(T)
  @x = 1

  def x
    @x
  end
end

class Foo
  include Moo(Int32)
end

Foo.new.x
