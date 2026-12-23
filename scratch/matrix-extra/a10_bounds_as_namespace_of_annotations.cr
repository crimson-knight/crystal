module Bounds
  annotation Range
  end
  annotation Bounds
  end
end
@[Bounds::Range(1, 5)]
class Row
  @[Bounds::Bounds(3)]
  def read
    4
  end
end
puts {{ Row.annotation(Bounds::Range)[1] }}
puts {{ Row.methods.first.annotation(Bounds::Bounds)[0] }}
