class Foo
  def foo
    with self yield
  end
end

class Bar
  def bar
    Foo.new.foo do
      baz &+ 1
    end
  end

  def baz
    1
  end
end

Bar.new.bar
