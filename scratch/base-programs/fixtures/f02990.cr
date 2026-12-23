class Object
  def foo
    bar
  end

  def bar
    'a'
  end
end

class Foo(T)
  def bar
    1
  end
end

Foo(Int32).new.foo.to_i!
