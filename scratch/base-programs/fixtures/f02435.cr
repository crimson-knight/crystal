class Foo
  def foo(*, x a)
    a
  end
end

class Bar < Foo
  def foo(*, x b)
    super
  end
end

Bar.new.foo(x: 1)
