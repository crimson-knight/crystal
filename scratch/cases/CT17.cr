class Box(T)
  @[Bounds(x: 1..2)]
  def self.read(x : Int32)
    raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
    x
  end
end
