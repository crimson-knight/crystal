macro limits(x)
  @[Bounds(x: 1..2)]
  y = 1
end
def go
  [1].each { limits(1) }
  1
end
p 2
