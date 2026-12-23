class Foo
  protected def foo
    1
  end

  class Bar
    def bar
      Foo.new.foo
    end
  end
end

Foo::Bar.new.bar
