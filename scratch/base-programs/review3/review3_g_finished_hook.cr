macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  macro finished
    def mark(n)
      n + 100
    end
  end
  def go
    mark(1)
  end
end
p Foo.new.go
