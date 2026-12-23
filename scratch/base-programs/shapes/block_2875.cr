macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Marker
  def mark(name = 1)
    name
  end
end

def configure(&)
  {{ "with Marker.new yield".id }}
end

class Foo
  def go
    configure { mark 1 }
    1
  end
end

p(Foo.new.go)
