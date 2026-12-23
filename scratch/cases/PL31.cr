class Crate
  @[Bounds(port: 1..2)]
  def initialize(@port : Int32)
  end
end
p Crate.new(1)
