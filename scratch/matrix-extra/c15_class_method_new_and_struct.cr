struct Port
  getter value : UInt16
  @[Bounds(value: 1..UInt16::MAX)]
  def self.new(value : Int32)
    new(value.to_u16)
  end
  @[Bounds(value: 1..UInt16::MAX)]
  def initialize(@value : UInt16)
  end
  def_equals_and_hash @value
end
puts Port.new(5).value
puts Port.new(5) == Port.new(5_u16)
