macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Crate(T)
  def go
    T.mark(1)
  end
end
class Foo
  def self.mark(n)
    n + 100
  end
end
p Crate(Foo).new.go
