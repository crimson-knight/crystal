class Foo
end

class Bar < Foo
  def foo
    1
  end
end

class Baz < Foo
  def foo
    'a'
  end
end

a = Bar.new.as(Foo)
if a.is_a?(Bar) || a.is_a?(Baz)
  a.foo
else
  nil
end
