class Foo
  def foo
    Bar.new.bar
  end

  class Bar
    protected def bar
      1
    end
  end
end

Foo.new.foo
