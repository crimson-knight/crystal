module Foo(T)
  @x : Int32?

  def x
    @x
  end
end

class Bar
  include Foo(Int32)
end

Bar.new.x
