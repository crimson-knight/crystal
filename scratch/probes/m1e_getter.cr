macro limits
  @[Bounds(x: 1..2)]
  def bounded(x : Int32) : Int32
    x
  end
end
limits
class Foo
  getter limits : Int32 = 1
  def go : Int32
    limits + 1
  end
end
Foo.new.go
