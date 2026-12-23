def foo
  with 1 yield
end

class Foo
  def bar
    foo do
      baz
    end
  end
end

Foo.new.bar
