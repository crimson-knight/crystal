class Crate(T)
end
class Many(*T)
end
module Shelf(T)
end
class Sub(U) < Crate(U.class)
  def a(x : T)
    x
  end
end
p Sub(Int32).new.a(Int32)
