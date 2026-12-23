class Crate
  @[Bounds(size: 1..2)]
  def initialize(size : Int32)
    raise ArgumentError.new("Invalid size") unless 1 <= size <= 2
  end
end
