macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Marker
  def mark
    3
  end
end

class Foo
  def go(&)
    with Marker.new yield
  end

  def go(&)
    previous_def() { mark }
    1
  end
end

p(Foo.new.go { 1 })
