require "prelude"

class Foo
  def foo(x)
    super
  end
end

Foo.new.foo(1)
