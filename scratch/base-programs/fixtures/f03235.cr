class Foo
  def foo(other)
    1
  end
end

class Bar < Foo
  def foo(other : Int)
    2
  end
end

bar1 = Bar.new
bar1.foo(1 || 1.5)
