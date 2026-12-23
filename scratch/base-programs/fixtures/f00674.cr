class Foo
  def foo(x : self)
    1
  end

  def foo(x)
    1.5
  end
end

a = Foo.new
a.foo(a)
