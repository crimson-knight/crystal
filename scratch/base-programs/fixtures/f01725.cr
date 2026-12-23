module Foo(T)
  def foo(x : T)
    x
  end
end

class Bar
  include Foo(Int)
end

Bar.new.foo(1.5)
