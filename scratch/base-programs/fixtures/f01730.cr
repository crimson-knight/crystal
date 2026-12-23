module Foo(T)
  def foo(x : T)
    x
  end
end

class Bar(U)
  include Foo(U)
end

Bar(Int32).new.foo(1.5)
