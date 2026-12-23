module Foo(T)
  def foo
    T
  end
end

class Bar(U)
  include Foo(self)
end

class Baz < Bar(Int32)
end

Baz.new.foo
