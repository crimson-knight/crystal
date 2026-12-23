class Foo
  def foo
    1
  end
end

def a
  with Foo.new yield
end

module Bar
  x = a { foo }
end
x
