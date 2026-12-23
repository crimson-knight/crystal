@[Bounds(x: {1..5, "bad %{value} " \
  "and more"})]
def read(x : Int32)
  x
end
puts read(1)
