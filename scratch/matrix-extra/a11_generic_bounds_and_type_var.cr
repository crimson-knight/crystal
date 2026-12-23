class Bounds(T)
  def initialize(@low : T, @high : T)
  end
  def span
    @high - @low
  end
end
class Holder(Bounds)
  def initialize(@item : Bounds)
  end
  def item : Bounds
    @item
  end
end
puts Bounds.new(1, 5).span
puts Bounds(Float64).new(1.0, 5.5).span
puts Holder.new("x").item
