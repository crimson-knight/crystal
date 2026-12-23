class Sub(U)
  @[Bounds(x: :non_nil)]
  def a(x : U)
    x
  end
end
p Sub(Int32?).new.a(nil)
