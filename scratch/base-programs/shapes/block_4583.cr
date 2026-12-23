macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def mark(name = 1)
    name
  end

  def go
    {1, 2}.map { mark 1 }
    1
  end
end

p(Foo.new.go)
