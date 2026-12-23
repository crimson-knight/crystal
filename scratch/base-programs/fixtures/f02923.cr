require "prelude"

lib LibFoo
  struct Point
    x, y : Int32
  end
end

point = LibFoo::Point.new x: 1, y: 2
point.to_s
