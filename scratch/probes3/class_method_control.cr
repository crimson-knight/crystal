macro limits
  @[Bounds(x: 1..2)]
  def bounded(x : Int32) : Int32
    x
  end
end
limits
class Foo
  def self.limits : Int32
    1
  end
  def self.go : Int32
    limits
  end
end
p Foo.go
