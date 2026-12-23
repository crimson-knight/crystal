macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(n)
    n + 100
  end
  def go(x = mark(1))
    x
  end
end
p Foo.new.go
