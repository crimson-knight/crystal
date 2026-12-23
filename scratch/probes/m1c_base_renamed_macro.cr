macro other
  @[Bounds(x: 1..2)]
  def bounded(x : Int32) : Int32
    x
  end
end
other
class Foo
  def limits : Int32
    1
  end
  def go : Int32
    limits
  end
end
Foo.new.go
