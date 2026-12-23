PAIR = [4, 5]
ITEMS = [*PAIR]
@[Bounds(v: 2..2)]
def count(v : Array(Int32) = ITEMS) : Int32
  raise ArgumentError.new("Invalid v") unless v.size == 2
  v.size
end
