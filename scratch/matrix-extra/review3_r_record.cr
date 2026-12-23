macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

record Foo, mark : Int32 do
  def go
    mark
  end
end
p Foo.new(3).go
