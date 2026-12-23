def foo(x)
end

class Foo
  def initialize
    @x = 1 || foo(self.class)
  end

  def x
    @x
  end
end

Foo.new.x
