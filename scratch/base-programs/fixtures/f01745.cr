module Foo(T)
  def foo : T
    Bar(Int32).new
  end
end

class Bar(U)
  include Foo(self)
end

class Baz < Bar(Float64)
end

Baz.new.foo
