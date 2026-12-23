class Foo(T)
  def foo(x : Foo(T))
  end
end

Foo(1).new.foo(Foo(2).new)
