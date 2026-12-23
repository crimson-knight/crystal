macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  property mark : Int32 = 5
  def go
    mark
  end
end
p Foo.new.go
