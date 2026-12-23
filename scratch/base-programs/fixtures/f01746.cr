module Foo(T)
  def foo : T
    Baz2.new
  end
end

class Bar(U)
  include Foo(self)
end

class Baz1 < Bar(Int32)
end

class Baz2 < Bar(Float64)
end

Baz1.new.foo
