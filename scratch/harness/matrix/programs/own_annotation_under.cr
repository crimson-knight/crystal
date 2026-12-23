module Crystal
  # Mine.
  annotation Bounds
  end
end

@[Crystal::Bounds("a")]
class Row
end
puts {{ Row.annotation(Crystal::Bounds)[0] }}
