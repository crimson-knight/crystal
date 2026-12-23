require "prelude"

class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

foo = 1 == 2 ? nil : Foo.new
x = foo.as(Foo)
x.foo
