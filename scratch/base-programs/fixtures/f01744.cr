module Foo(T)
  def foo : T
    Baz.new
  end
end

class Bar(U)
  include Foo(self)
end

class Baz < Bar(Int32)
end

Bar(Int32).new.foo
