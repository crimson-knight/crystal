macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def self.mark(name = 1)
    name
  end

  def self.go
    [1].each { mark 1 }
    1
  end
end

p(Foo.go)
