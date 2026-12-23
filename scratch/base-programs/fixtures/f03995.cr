module Foo(T)
end

class Bar
  include Foo(Int32)

  def foo
    1
  end
end

foo = Bar.new.as(Foo(Int32))
foo.responds_to?(:foo)
