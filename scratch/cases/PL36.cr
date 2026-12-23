macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(name : Int32) : Int32
    name
  end

  def go : Int32
    mark(1)
  end
end
p Foo.new.go
