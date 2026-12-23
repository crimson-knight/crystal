class Foo
end

class Bar < Foo
  def foo
  end
end

x = Foo.new || Bar.new
x.foo
