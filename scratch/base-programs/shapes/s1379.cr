macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

abstract class Base
  def go
    mark(1)
    1
  end
end

class Foo < Base
  def mark(name = 1)
    name
  end
end
