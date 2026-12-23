class Foo
  def foo
    bar
  end

  def bar
    self
  end
end

Foo.new.foo
