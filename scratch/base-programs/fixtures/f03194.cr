struct Bar
  @x = 1

  def set
    @x = 2
  end

  def x
    @x
  end
end

class Foo
  @bar = Bar.new

  def set
    bar.set
  end

  def bar
    @bar
  end
end

foo = Foo.new
foo.set
foo.bar.x
