class Maker
  def initialize(**opts)
  end

  @[Bounds(x: 1..2)]
  def check(x : Int32)
    raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
    x
  end
end
