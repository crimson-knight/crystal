class Other
  private LIMIT = 5
end
@[Bounds(x: 1..Other::LIMIT)]
def read(x : Int32)
  x
end
puts read(1)
