macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Outer(T)
  class Foo
    def self.mark(n)
      n + 100
    end
  end
  def go
    Foo.mark(1)
  end
end
p Outer(Int32).new.go
