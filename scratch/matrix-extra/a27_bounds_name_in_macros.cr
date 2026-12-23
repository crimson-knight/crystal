macro bounds(name)
  def {{ name.id }}_bounds
    1..2
  end
end
class Row
  bounds width
  def bounds
    3
  end
end
puts Row.new.width_bounds
puts Row.new.bounds
puts {{ @top_level.has_constant?("Bounds").stringify }}
puts {{ parse_type("Bounds").resolve?.stringify }}
puts {{ parse_type("::Bounds").resolve?.stringify }}
