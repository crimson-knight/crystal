class Maker
  def initialize(*args : Int32)
  end

  @[Bounds(x: 1..2)]
  def check(x : Int32)
  end
end
