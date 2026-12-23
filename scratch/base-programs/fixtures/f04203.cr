class Foo
  def initialize
    @x = 1
  end
  def foo
    @x
  end
end

class Bar < Foo
  def foo
    @x &+ 1
  end
end

a = Bar.new || Foo.new
a.foo
