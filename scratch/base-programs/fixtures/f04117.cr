class Foo
  def foo
    bar
  end

  def bar
    1
  end
end

class Bar < Foo
  def foo
    super
  end

  def bar
    2
  end
end

b = Bar.new
b.foo
