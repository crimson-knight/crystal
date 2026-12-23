class Item
end

@[Bounds(x: 0..2)]
def take(x : Array(Item?)) : Int32
  raise ArgumentError.new("Invalid x") unless x.size <= 2
  x.size
end
