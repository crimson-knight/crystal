class Foo(T)
  def foo(x : T)
    x
  end
end

foo = Foo(->).new
foo.foo ->{ 1 }
