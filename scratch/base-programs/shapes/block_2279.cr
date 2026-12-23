macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def self.go
    [1].each { mark }
    1
  end
end
