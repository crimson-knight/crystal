macro mark(name)
  @[Bounds(x: 1..2)]
  def marked(x : Int32)
  end
end
mark(1)

class Foo
  def self.mark(name)
    name
  end

  def go
    mark(1)
  end
end
