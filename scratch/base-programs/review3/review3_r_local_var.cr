macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def go
    mark = 1
    mark
  end
end
p Foo.new.go
