class Foo(N)
  def foo : Foo(N)
    self
  end
end

f = Foo(1).new
f.foo
