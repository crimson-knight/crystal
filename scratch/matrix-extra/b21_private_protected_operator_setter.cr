class Row
  getter size : Int32 = 0
  @[Bounds(value: 1..5)]
  private def set(value : Int32)
    @size = value
  end
  @[Bounds(size: 1..5)]
  def size=(@size : Int32)
  end
  @[Bounds(other: 1..5, returns: 0..10)]
  protected def +(other : Int32) : Int32
    set(other)
    size + other
  end
  @[Bounds(other: 1..5)]
  def add(other : Int32 = 3)
    self + other
  end
end
r = Row.new
r.size = 4
puts r.add
puts r.size
