class Foo
  def foo(x : Int)
    1.1
  end

  def foo(x : self)
    1
  end
end

x = Foo.new.foo(Foo.new)
