LIMIT = 10
@[Bounds(x: 1..LIMIT)]
def read(x : Int32, y : LIMIT) forall LIMIT
  x
end
puts read(1, "a")
