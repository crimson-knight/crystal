macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def go
    [1].map { |mark| mark }
  end
end
p Foo.new.go
