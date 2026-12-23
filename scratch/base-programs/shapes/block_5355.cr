macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Base
  def mark
    3
  end
end

class Foo < Base
  def self.go
    {1, 2}.map { mark }
    1
  end
end
