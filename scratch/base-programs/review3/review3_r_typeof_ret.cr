macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def self.mark(n)
    n + 100
  end
  def go : typeof(mark(1))
    1
  end
end
p Foo.new.go
