class Foo(N)
  def foo : Foo(N)
    self
  end
end

f = Foo(1_i128).new
f.foo
