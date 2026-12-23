module Foo(T)
  def foo
    T
  end
end

class Baz(X)
end

class Bar(U)
  include Foo(Baz(U))
end

Bar(Int32).new.foo
