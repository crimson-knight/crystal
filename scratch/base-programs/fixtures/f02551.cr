class Foo
  def foo
    1
  end
end

class Bar < Foo
end

a = Foo.new || Bar.new
a.foo
