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
    {1, 2}.map { mark }
    1
  end
end

p(Foo.new.go)
