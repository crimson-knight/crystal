class Foo
  def foo
  end
end

class Bar < Foo
end

class Baz < Foo
end

x = Foo.new || Bar.new || Baz.new
x.foo
