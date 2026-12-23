abstract class Shape
  LIMIT = 3
  @[Bounds(x: 1..LIMIT, returns: 1..9)]
  abstract def read(x : Int32) : Int32
end
class Square < Shape
  LIMIT = 9
  @[Bounds(x: 1..LIMIT)]
  def read(x : Int32) : Int32
    x + LIMIT
  end
end
class Square
  @[Bounds(x: 2..LIMIT)]
  def read(x : Int32) : Int32
    previous_def + 1
  end
end
puts Square.new.read(1)
puts {{ Square.methods.select(&.name.==("read")).map(&.annotation(Crystal::MethodBounds).named_args.stringify).stringify }}
