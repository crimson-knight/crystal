macro limits
  @[Bounds(x: 1..2)]
  def bounded(x : Int32) : Int32
    x
  end
end
limits
class Base
  def limits : Int32
    1
  end
end
class Foo < Base
  def go : Int32
    limits
  end
end
Foo.new.go
