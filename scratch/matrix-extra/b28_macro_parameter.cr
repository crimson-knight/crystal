macro make(@[Bounds(x: 1..2)] value)
  {{ value }}
end
puts make(1)
