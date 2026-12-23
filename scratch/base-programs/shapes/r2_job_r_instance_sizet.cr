macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

module Marks(T)
  def go
    mark(1)
  end
end
class Foo
  include Marks(Int32)
  def mark(n)
    n + 100
  end
end
p Foo.new.go
