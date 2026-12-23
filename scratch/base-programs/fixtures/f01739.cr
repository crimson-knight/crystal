module Foo(T)
  def foo(x : T)
    x
  end
end

class Bar(U)
  include Foo(self)
end

Bar(Int32).new.foo Bar(Int32).new
