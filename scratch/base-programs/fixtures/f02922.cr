lib LibC
  struct Point
    x, y : Int32
  end
end

point = LibC::Point.new x: 1, y: 2
point.x &+ point.y
