class Foo
  def foo(x : self)
    1
  end
end

class Bar < Foo
end

a = Foo.new
a.foo(Bar.new)
