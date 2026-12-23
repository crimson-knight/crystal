module Shelf(T)
end
class Sub(U)
  include Shelf(U)
  def a(x : Array(T))
    x
  end
end
p Sub(Int32).new.a([1])
