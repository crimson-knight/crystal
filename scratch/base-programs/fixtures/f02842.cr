class Foo
  def foo
    yield 1
    nil
  end
end

class Bar
  def foo
    yield 2
    Reference.new
  end
end

a = Foo.new || Bar.new
a.foo {}
