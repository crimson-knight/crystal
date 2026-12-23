require "prelude"

class Foo
  def initialize(@x : NoReturn)
  end

  def x
    @x
  end
end

def foo(s)
  Foo.new(s.x)
end

def bar
  ->(s : Foo) { ->foo(Foo) }
end

bar

1
