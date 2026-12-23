class Foo
  def initialize
    @x = 1
  end

  def foo
    with self yield
  end

  def coco
    @x &+ 1
  end
end

class Bar
  def bar
    Foo.new.foo do
      coco
    end
  end
end

Bar.new.bar
