class Foo(T)
end

class Bar(T) < Foo(T)

  def foo
    1
  end
end

foo = Bar(Int32).new.as(Foo(Int32))
foo.responds_to?(:foo)
