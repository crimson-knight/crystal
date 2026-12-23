class Foo(T)
end

class Bar(U) < Foo(U)
  def foo(x : T)
    x
  end
end

Bar(Int32).new.foo(1)
