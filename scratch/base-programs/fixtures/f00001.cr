abstract class Foo
  abstract def foo
end

class Bar < Foo
  def foo
    1
  end
end

class Baz < Foo
  def foo
    2
  end
end

b = Bar.new || Baz.new
b.foo
