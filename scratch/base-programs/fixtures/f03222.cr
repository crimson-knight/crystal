class Foo
  def foo(x = 1)
    2
  end
end

class Bar < Foo
  def foo(x)
    'a'
  end
end

bar = Bar.new
bar.foo
