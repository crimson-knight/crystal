class Crate(T)
end
class Many(*T)
end
module Shelf(T)
end
class Sub(*U) < Crate(Int32)
  def a(x : Tuple(*U))
    x
  end
end
p Sub(Int32, Nil).new.a({1, nil})
