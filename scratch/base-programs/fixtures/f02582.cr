class Foo
  protected def foo
    1
  end
end

class Bar < Foo
  def bar
    Foo.new.foo
  end
end

Bar.new.bar
