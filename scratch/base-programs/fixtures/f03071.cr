require "prelude"

def foo
  a = 1
  b = 2
  a &+ b
end

CONST = foo()

class Foo
  @@foo : Int32
  @@foo = CONST

  def self.foo
    @@foo
  end
end

Foo.foo
