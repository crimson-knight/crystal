class Foo
  def foo
    -> { bar }
  end

  def bar
  end
end

Foo.new.foo
1
