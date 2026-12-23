@[Bounds(x: 1..10)]
def scaled(x : Int32 = 0)
  raise ArgumentError.new("Invalid x") unless 1 <= x <= 10
  x
end
