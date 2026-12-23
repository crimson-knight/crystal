class Foo
  def foo
    yield
  end
end

def bar
  1
end

Foo.new.foo { bar }
