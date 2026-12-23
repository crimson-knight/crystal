class Box(T)
end
class Sub(U) < Box(U)
  @[Bounds(x: 1..2)]
  def a(x : Array(T))
    x
  end
end
Sub(Int32).new.a([1])
