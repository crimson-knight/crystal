ONE = TWO
TWO = ONE
@[Bounds(v: 1..2)]
def name(v : String = ONE) : String
  raise ArgumentError.new("Invalid v") unless 1 <= v.size <= 2
  v
end
