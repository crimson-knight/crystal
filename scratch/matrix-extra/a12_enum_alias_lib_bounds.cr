lib LibC
  struct Bounds
    low : Int32
    high : Int32
  end
end
@[Flags]
enum Bounds
  Low
  High
end
module Inner
  alias Bounds = Tuple(Int32, Int32)
  def self.pair : Bounds
    Bounds.new(1, 2)
  end
end
b = LibC::Bounds.new
b.high = 4
puts b.high
puts Bounds::Low | Bounds::High
puts Inner.pair
