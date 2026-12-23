macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Marker
  def mark(name = 1)
    name
  end
end

macro run_it
  with Marker.new yield
end

def configure(&)
  run_it
end

class Foo
  def go
    configure { mark(1) }
    1
  end
end

p(Foo.new.go)
