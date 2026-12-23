module Foo(T)
  def foo(x : T)
    x
  end
end

class Bar(U)
  include Foo(self)
end

class Baz < Bar(Int32)
end

Bar(Int32).new.foo Baz.new
