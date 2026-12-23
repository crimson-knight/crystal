class Crate(T)
end
class Sub(U) < Crate(U)
  def a(x : T)
    x
  end
end
p Sub(Int32?).new.a(nil)
