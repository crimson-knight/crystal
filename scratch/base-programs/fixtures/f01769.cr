module Foo(T)
  def foo
    T
  end
end

module Bar(T)
  include Foo(T)

  def foo
    super
  end
end

class Baz(T)
  include Bar(T)
end

Baz(Int32).new.foo
