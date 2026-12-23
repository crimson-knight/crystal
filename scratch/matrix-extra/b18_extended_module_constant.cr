module Limits
  MAX_ROWS = 5
end
class Row
  extend Limits
  @[Bounds(x: 1..MAX_ROWS)]
  def self.read(x : Int32)
    x + MAX_ROWS
  end
end
puts Row.read(1)
