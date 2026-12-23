class Box(T)
end
class Sub(U) < Box(U)
  @[Bounds(x: :non_nil)]
  def a(x : T)
    x
  end
end
Sub(Int32?).new.a(nil)
