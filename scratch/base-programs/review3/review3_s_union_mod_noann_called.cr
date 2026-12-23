class Crate(T)
end
class Many(*T)
end
module Shelf(T)
end
class Sub(*U)
  include Shelf(Union(*U))
  def a(x : T)
    x
  end
end
p Sub(Int32, Nil).new.a(nil)
