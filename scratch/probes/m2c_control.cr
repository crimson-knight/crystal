macro limits
  @[Bounds(x: 1..2)]
  y = 1
end
class Foo
  def go : Int32
    limits
    1
  end
end
