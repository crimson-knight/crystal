class Foo(T)
  def foo(x : T, y : U, z : V) forall U, V
  end
end

Foo(Int32).new.foo("", "", "")
