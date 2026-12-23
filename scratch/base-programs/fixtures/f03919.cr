class Foo
  def initialize(@e : Int32)
  end

  def on_something
    @e
  end
end

def _on_(p : Foo*)
  p.value.on_something
end

c = ->_on_(Foo*)
a = Foo.new(12)
a.on_something

c.call(pointerof(a))
