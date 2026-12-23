class Box(T)
end
class Sub < Box(Int32)
  def a(x : T) : Int32
    x
  end
end
puts Sub.new.a(1)
