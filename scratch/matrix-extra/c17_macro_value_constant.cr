LIMIT = {{ 5 * 2 }}
@[Bounds(x: 1..LIMIT)]
def read(x : Int32)
  x
end
puts read(1)
