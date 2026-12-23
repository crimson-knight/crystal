class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    1.5
  end
end

a = Foo.new || Bar.new
a.foo
