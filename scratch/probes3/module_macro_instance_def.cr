macro limits
  @[Bounds(x: 1..2)]
  def bounded(x : Int32) : Int32
    x
  end
end
limits
module Has
  def limits : Int32
    1
  end
end
struct Foo
  include Has
  def go : Int32
    limits
  end
end
p Foo.new.go
