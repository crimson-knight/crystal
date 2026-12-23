class Row(Bounds)
  @[Bounds(x: 1..2)]
  def read(x : Int32)
    x
  end
end
puts Row(Int32).new.read(1)
