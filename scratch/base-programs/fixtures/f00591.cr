class Foo
  def foo
    -> { self.bar }
  end

  def bar
  end
end

Foo.new.foo
1
