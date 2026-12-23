class Crate(T)
end
class Many(*T)
end
module Shelf(T)
end
class Sub(*U) < Crate(Union(*U))
  def a(x : Array(T))
    x
  end
end
p Sub(Int32, Nil).new.a([1, nil])
