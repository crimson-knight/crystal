class Foo
  def initialize(@x : Int32)
  end

  def foo(x)
    @x &+ x
  end

  def bar
    ->foo(Int32)
  end
end

f = Foo.new(1).bar
f.call(2)
