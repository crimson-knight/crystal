@[Bounds(v: 1..2)]
def ok(v : Int32)
  raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
  v
end
F = ->(x : Int32) do
  @[Bounds(x: 1..2)]
  y = x
  y
end
p F.call(1)
