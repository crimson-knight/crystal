module Geo
  record Bounds, width : Int32
end
include Geo
p Geo::Bounds.new(3).width
