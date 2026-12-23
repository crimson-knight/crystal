class Box(N)
  @[Bounds(x: 1..N)]
  def a(x : Int32)
  end
end
Box(5).new.a(1)
