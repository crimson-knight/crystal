abstract class Shape
  abstract def area : Int32
end

class Circle < Shape
  def area : Int32
    ARGV.size &+ 3
  end
end

class Point
  def initialize(@x : Int32, @y : Int32)
  end

  def y
    @y
  end
end
