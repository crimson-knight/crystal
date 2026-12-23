class Foo
  def foo
    with self yield
  end
end

class Bar
  def initialize
    @x = 1
  end

  def bar
    Foo.new.foo do
      @x &+ 1
    end
  end
end

Bar.new.bar
