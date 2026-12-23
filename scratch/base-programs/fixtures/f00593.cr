def bar
  yield
end

class Foo
  def foo
    ->{ bar { self } }
  end
end

Foo.new.foo
1
