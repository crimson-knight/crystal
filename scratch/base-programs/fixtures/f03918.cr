require "prelude"

class Bar
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Foo
  def on_something
    Bar.new(1)
  end
end

def _on_(p : Foo*)
  p.value.on_something.x
end

c = ->_on_(Foo*)
a = Foo.new
c.call(pointerof(a))
