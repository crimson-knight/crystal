macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

abstract class Base(T)
  def go
    mark
    1
  end
end

class Foo(U) < Base(U)
  def mark
    3
  end
end
