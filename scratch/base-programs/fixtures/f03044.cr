module Moo(T)
  @x = 123

  def x
    @x
  end
end

class Foo
  include Moo(Int32)
end

Foo.new.x
