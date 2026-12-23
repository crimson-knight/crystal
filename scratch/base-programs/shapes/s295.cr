macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Base
  def self.mark(name = 1)
    name
  end
end

class Foo < Base
  def self.go
    mark(1)
    1
  end
end
