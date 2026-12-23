macro mark(name)
  @[Bounds(x: 1..2)]
  def marked(x : Int32)
  end
end
mark(1)
class Foo
  def mark(name)
    name + 100
  end
end
def configure(&)
  with Foo.new yield
end
configure do
  list = [] of typeof(mark(1))
  list << 3
  p list
end
