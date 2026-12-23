require "prelude"

def foo
  a = 1
  b = 2
  a + b
end

class Foo
  def self.foo
    CONST
  end
end

x = Foo.foo

CONST = foo

x
