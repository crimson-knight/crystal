module Shelf(T)
end
class Sub(U)
  include Shelf(U)
  def a(x : T)
    x
  end
end
p Sub(Int32?).new.a(nil)
