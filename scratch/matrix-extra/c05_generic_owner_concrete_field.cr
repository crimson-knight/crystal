class Box(T)
  MAX = 4
  @[Bounds(x: 1..MAX, items: 0..MAX, other: :non_nil)]
  def read(x : Int32, items : Array(Int32), other : Box(Int32), item : T)
    x
  end
  class Inner
    @[Bounds(x: 1..MAX)]
    def read(x : Int32)
      x
    end
  end
end
puts Box(String).new.read(1, [1], Box(Int32).new, "a")
puts Box::Inner.new.read(2)
