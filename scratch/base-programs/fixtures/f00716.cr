module Bar
  def foo
    'a'
  end
end

module Moo(T)
end

class Foo
  include Moo(Int32)

  def foo(x)
    1
  end
end

module Moo(T)
  include Bar
end

Foo.new.foo
