class Crate(T)
end
class Sub < Crate(Int32)
  @[Bounds(x: 1..2)]
  def a(x : T) : Int32
    x
  end
end
p Sub.new.a(1)
