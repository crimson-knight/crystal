macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

module Goes
  def go
    mark(1)
  end
end
class Base
  extend Goes
end
class Foo < Base
  def self.mark(n)
    n + 100
  end
end
p Foo.go
