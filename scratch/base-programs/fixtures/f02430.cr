class Foo
  def foo
    @x = 1
  end
end

class Bar < Foo
  def foo
    super
  end
end

bar = Bar.new
bar.foo
bar
