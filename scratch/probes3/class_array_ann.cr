class Crate(T)
end
class Sub(U) < Crate(U)
  @[Bounds(x: 1..2)]
  def a(x : Array(T))
    x
  end
end
p Sub(Int32).new.a([1])
