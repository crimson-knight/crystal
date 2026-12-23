class Box(N)
end
class Sub < Box(5)
  @[Bounds(x: 1..2)]
  def a(x : StaticArray(Int32, N))
  end
end
