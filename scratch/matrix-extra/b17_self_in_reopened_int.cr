struct Int32
  @[Bounds(other: 1..5, returns: 0..10)]
  def plus_small(other : self) : self
    self + other
  end
end
puts 1.plus_small(2)
