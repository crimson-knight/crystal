class Foo
  protected def foo
    1
  end

  def bar
    self.foo
  end
end

Foo.new.bar
