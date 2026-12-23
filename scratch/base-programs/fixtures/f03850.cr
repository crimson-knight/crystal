class Foo
  def initialize
    @a = 1
  end

  def foo
    pointerof(@a)
  end
end

class Bar < Foo
end

foo = Foo.new || Bar.new
x = foo.foo
x.value
