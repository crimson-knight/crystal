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
module Mid
  include Goes
end
class Foo
  include Mid
  def mark(n)
    n + 100
  end
end
p Foo.new.go
