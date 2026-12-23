class Row
  LIMIT = 5
end
@[Bounds(x: 1..LIMIT)]
def Row.read(x : Int32)
  x + LIMIT
end
puts Row.read(1)
