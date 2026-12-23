require "prelude"

class Foo
  def foo
  end
end

def a_foo
  Foo.new
end

THE_FOO.foo

THE_FOO = a_foo
