enum Mode
  Read
  Write
  @[Bounds(size: 1..3, returns: 0..10)]
  def weigh(size : Int32) : Int32
    value + size
  end
  @[Bounds(value: 0..1)]
  def self.pick(value : Int32) : self
    from_value(value)
  end
end
puts Mode::Write.weigh(2)
puts Mode.pick(1)
