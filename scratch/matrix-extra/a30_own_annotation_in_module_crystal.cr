module Crystal
  annotation Bounds
  end
end
@[Crystal::Bounds("a")]
class Row
end
puts {{ Row.annotation(Crystal::Bounds)[0] }}
