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
def read(x : T) forall T
  T.limits
end
p read(Row.new)
