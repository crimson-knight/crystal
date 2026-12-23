macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(a, b)
    a + b
  end
  def go
    mark(1, 2)
  end
end
p Foo.new.go
