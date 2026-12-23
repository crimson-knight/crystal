class Foo
  def foo(*, x)
    x
  end
end

class Bar < Foo
  def foo(*, x)
    super x: x || 'a'
  end
end

Bar.new.foo(x: 1)
