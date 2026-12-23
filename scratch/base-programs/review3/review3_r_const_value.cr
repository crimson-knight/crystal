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
  LIMIT = mark(1)
end
p Foo::LIMIT
