macro limits
  @[Bounds(x: 1..2)]
  def bounded(x : Int32) : Int32
    x
  end
end
limits
class Foo
  def limits : Int32
    1
  end
  def go : Int32
    self.limits
  end
end
p Foo.new.go
