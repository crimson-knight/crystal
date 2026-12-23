module Foo(T)
  def foo
    T
  end
end

class Bar(T)
  include Foo(T)

  def foo
    super
  end
end

Bar(Int32).new.foo
