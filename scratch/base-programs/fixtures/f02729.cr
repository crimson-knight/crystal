class Foo
  def x
    with self yield
  end

  def y
    yield
  end
end

def bar
  yield
end

foo = Foo.new
foo.x do
  bar do
    y do
      1
    end
  end
end
