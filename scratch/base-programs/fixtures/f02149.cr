module Foo(T)
end

class Bar
  include Foo(Int32)

  def foo
    'a'
  end
end

class Baz(T)
  include Foo(T)

  def foo
    ""
  end
end

x = Baz(Int32).new.as(Foo(Int32))
if x.responds_to?(:foo)
  x.foo
end
