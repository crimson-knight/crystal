@[Bounds(x: 1..2)]
def pick(x : Int32, y : Object, z : Value)
  raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
  x
end
