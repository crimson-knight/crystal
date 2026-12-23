class Foo(T)
  def initialize(*@foo : *T)
  end

  def foo
    @foo
  end
end

Foo.new(1, 2).foo
