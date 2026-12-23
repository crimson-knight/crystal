class Foo
end

class Bar < Foo
  def foo
    1
  end
end

foo = Bar.new || Foo.new
foo.responds_to?(:foo)
