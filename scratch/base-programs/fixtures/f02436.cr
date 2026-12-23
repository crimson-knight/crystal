class Foo
  def foo(**opts)
    opts
  end
end

class Bar < Foo
  def foo(**opts)
    super
  end
end

Bar.new.foo(x: 1, y: 'a')
