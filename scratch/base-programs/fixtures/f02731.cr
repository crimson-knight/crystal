class Foo
  def foo
    with self yield
  end
end

Foo.new.foo do
  @foo
end
