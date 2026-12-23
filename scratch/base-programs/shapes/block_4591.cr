macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def self.go
    {1, 2}.map { mark }
    1
  end
end

p(Foo.go)
