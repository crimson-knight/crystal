module Box(T)
end
class Sub(U)
  include Box(U)
  @[Bounds(x: 1..2)]
  def a(x : Array(T))
    x
  end
end
