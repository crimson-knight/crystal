macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Marker
  def mark(name = 1)
    name
  end
end

class Base
  def go(&)
    with Marker.new yield
  end
end

class Foo < Base
  def go(&)
    super() { mark(1) }
    1
  end
end

p(Foo.new.go { 1 })
