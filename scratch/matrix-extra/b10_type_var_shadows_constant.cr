LIMIT = 10
class Buffer(LIMIT)
  @[Bounds(x: 1..LIMIT)]
  def read(x : Int32)
    x
  end
end
puts Buffer(5).new.read(1)
