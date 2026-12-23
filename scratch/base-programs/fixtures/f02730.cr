class Foo
  def x
    with self yield
  end

  macro y
    1
  end
end

def bar
  yield
end

foo = Foo.new
foo.x do
  y
end
