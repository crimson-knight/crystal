class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo(x)
    'a'
  end
end

class Baz < Bar
  def foo
    super()
  end
end

Baz.new.foo
