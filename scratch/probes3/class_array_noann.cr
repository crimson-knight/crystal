class Crate(T)
end
class Sub(U) < Crate(U)
  def a(x : Array(T))
    x
  end
end
p Sub(Int32).new.a([1])
