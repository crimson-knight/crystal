class Foo
  protected def foo
  end
end

class Bar
  def bar
    Foo.new.foo
  end
end

Bar.new.bar
