macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

abstract class Base
  def self.go
    1.times { mark }
    1
  end
end

class Foo < Base
  def self.mark(name = 1)
    name
  end
end

p(Foo.go)
