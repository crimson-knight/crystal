macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Object
  def go_mark
    mark(1)
  end
end
class Foo
  def mark(n)
    n + 100
  end
end
p Foo.new.go_mark
