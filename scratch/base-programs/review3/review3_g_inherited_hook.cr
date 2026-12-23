macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Base
  macro inherited
    def mark(n)
      n + 100
    end
  end
end
class Foo < Base
  def go
    mark(1)
  end
end
p Foo.new.go
