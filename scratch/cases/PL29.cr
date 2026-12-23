@[Bounds(v: 1..2)]
def ok(v : Int32)
  raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
  v
end
fun bounds_case_read : Int32
  @[Bounds(x: 1..2)]
  1
end
