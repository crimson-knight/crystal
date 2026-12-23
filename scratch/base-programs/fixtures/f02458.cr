class Foo
  def foo
    1
  end

  def foo(x)
    'a'
  end
end

class Bar < Foo
  def foo(x)
    {% begin %}
      super
    {% end %}
  end
end

Bar.new.foo(3)
