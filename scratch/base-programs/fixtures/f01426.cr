class Foo
  def initialize(**@foo : **{foo: Int32})
  end

  def foo
    @foo
  end
end

Foo.new(foo: 1).foo
