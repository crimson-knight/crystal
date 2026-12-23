record Bounds, low : Int32
module Crystal
  def self.area(b : Bounds) : Int32
    b.low
  end
end
puts Crystal.area(Bounds.new(4))
