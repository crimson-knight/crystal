class Foo
  def foo
    1
  end

  def bar
    foo
  end
end

Foo.new.bar
