module Foo
  def foo(x : self)
    1
  end
end

class Bar
  def foo(x)
    1.5
  end
end

class Baz < Bar
  include Foo
end

b = Baz.new
b.foo(Bar.new)
