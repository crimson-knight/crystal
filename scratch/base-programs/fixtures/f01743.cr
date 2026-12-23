module Foo(T)
  def foo : T
    Bar(Int32).new
  end
end

class Bar(U)
  include Foo(self)
end

Bar(Int32).new.foo
