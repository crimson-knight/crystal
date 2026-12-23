require "prelude"

lib LibNVG
  union Color
    array: Int32
  end
end

color = LibNVG::Color.new
color.to_s
