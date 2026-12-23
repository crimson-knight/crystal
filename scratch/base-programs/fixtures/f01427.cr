class Foo(T)
  def initialize(**@foo : **T)
  end

  def foo
    @foo
  end
end

Foo.new(foo: 1, bar: 2).foo
