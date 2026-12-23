class Box(T)
end
class Sub < Box(Int32)
  @[Bounds(x: 1..2)]
  def a(x : T) : Int32
    x
  end
end
Sub.new.a(1)
