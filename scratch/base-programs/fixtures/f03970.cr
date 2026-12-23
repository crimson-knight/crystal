require "prelude"

class Foo
  def initialize(@foo : Int32)
  end

  def foo
    @foo
  end
end

class Test
  @@cvar = Foo.new(1)

  def self.test
    proc = ->@@cvar.foo
    @@cvar = Foo.new(2)
    proc.call
  end
end

Test.test
