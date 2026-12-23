class Foo
  def bar
    1
  end
end

class Bar < Foo
  def bar
    2
  end
end

Bar.new.as?(Foo)
