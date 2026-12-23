macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(*, name)
    name + 100
  end
  def go
    mark(name: 1)
  end
end
p Foo.new.go
