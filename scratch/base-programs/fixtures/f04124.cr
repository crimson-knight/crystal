class Foo
  def initialize(@x : Int32)
  end

  def foo(z)
    z &+ @x
  end
end

class Bar < Foo
  def foo(z)
    ->(x : Int32) { x &+ super }
  end
end

f = Bar.new(1).foo(2)
f.call(3)
