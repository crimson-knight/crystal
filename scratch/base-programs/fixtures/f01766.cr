module Foo(T)
  def foo
    T
  end
end

module Bar(T)
  include Foo(T)
end

class Baz
  include Bar(Int32)
end

Baz.new.foo
