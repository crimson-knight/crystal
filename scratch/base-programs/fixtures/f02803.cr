class Foo
  def initialize
    @x = 1
  end
  def foo
    yield @x
  end
end

Foo.new.foo do |x|
  x &+ 1
end
