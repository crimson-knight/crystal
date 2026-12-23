macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  getter total = 0
  def initialize(&)
    with self yield
  end
  def mark(name)
    @total += name
  end
end
def go
  Foo.new { mark(1) }
end
p go.total
