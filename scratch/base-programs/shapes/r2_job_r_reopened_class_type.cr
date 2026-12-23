macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Class
  def go
    mark(1)
  end
end
class Foo
  def self.mark(n)
    n + 100
  end
end
p Foo.go
