module Foo(T)
  @x : Int32?

  def x
    @x
  end
end

module Bar(T)
  include Foo(T)
end

class Baz
  include Bar(Int32)
end

Baz.new.x
