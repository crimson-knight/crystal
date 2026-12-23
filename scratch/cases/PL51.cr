module Geo
  record Bounds, width : Int32
end
include Geo
p Bounds.new(3).width
