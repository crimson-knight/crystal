macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def go
    [1].each { mark }
    1
  end
end

p(Foo.new.go)
