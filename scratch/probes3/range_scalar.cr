class Crate(T)
end
class Sub(U) < Crate(U)
  @[Bounds(x: 1..2)]
  def a(x : T)
    x
  end
end
