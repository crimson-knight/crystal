@[Bounds(pair: :non_nil)]
def total(pair : Tuple(Int, Int))
  pair[0]
end
puts total({1, 2})
