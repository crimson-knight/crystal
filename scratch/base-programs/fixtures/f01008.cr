module It(T)
  def foo(x = 0)
    T
  end
end

class Foo(B)
  include It(B)
end

Foo(Int32).new.foo
