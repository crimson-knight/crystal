class Foo
  def foo(x)
    1
  end
end

class Bar < Foo
  def foo(x : Float64)
    1.1
  end
end

Bar.new.foo(1)
