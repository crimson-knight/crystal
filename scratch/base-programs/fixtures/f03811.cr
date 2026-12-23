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

foo = Bar.new.as?(Foo)
if foo
  foo.bar
else
  3
end
