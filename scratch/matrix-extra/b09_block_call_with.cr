macro mark(x)
  @[Bounds(x: 1..2)]
  y = {{x}}
end
class Foo
  def mark(name)
    name + 100
  end
end
def configure(&)
  with Foo.new yield
end
configure { p mark(1) }
