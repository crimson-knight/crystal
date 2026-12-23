class Box(T)
end
class Sub(U) < Box(U)
  def a(x : Array(T))
    x
  end
end
p Sub(Int32).new.a([1])
