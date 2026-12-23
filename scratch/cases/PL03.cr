@[Bounds(v: 1..2)]
def ok(v : Int32)
  raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
  v
end
class Holder
  SIZE = begin
    @[Bounds(x: 1..2)]
    1
  end

  def size
    SIZE
  end
end
p Holder.new.size
