macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Box(T)
  def go
    T.mark(1)
  end
end
class Foo
  def self.mark(n)
    n + 100
  end
end
p Box(Foo).new.go
