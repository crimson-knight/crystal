macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Base
  def mark(name = 1)
    name
  end
end

class Foo < Base
  def go
    1.times { mark }
    1
  end
end
