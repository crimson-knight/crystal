macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def mark(name = 1)
    name
  end

  def go
    1.times { mark }
    1
  end
end
