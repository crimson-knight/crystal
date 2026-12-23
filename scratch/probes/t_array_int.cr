@[Bounds(x: 1..2)]
def a(x : Array(Int))
  x.size
end
@[Bounds(x: :non_nil)]
def b(x : Array(Number))
end
a([1])
