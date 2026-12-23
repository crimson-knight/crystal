class T
  macro limits
    @[Bounds(x: 1..2)]
    y = 1
  end
end
class Row
  def self.limits
    7
  end
end
class Box(T)
  def read
    T.limits
  end
end
p Box(Row).new.read
