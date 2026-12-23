module Foo(T)
  @x : T?

  def x
    @x
  end
end

class Bar
  include Foo(Int32)
end

Bar.new.x
