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
  def go
    self.mark(1)
  end
end
p Foo.new.go
