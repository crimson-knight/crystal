def bar
  1
end

class Foo
  def foo
    ::bar
  end

  def bar
    'a'
  end
end

Foo.new.foo
