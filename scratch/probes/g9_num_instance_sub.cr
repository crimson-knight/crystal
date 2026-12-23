class Box(N)
end
class Sub < Box(5)
  @[Bounds(x: 1..N)]
  def a(x : Int32)
  end
end
Sub.new.a(1)
