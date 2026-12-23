class Bar
  def bar
  end
end

class Foo
  def initialize
    my_method
    @x = Bar.new
  end

  def my_method
    @x.bar
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
