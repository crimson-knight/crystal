macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

abstract class Base
  def go
    mark(1)
  end
end
class Foo < Base
  macro mark(n)
    {{n}} + 100
  end
end
p Foo.new.go
