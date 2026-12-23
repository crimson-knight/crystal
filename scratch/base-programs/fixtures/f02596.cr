class Foo
  class Bar(U)
    def bar
      Foo.new.foo
    end
  end

  protected def foo
    1
  end
end

Foo::Bar(Int32).new.bar
