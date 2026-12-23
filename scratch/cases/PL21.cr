@[Bounds(v: 1..2)]
def ok(v : Int32)
  raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
  v
end
alias MyBounds = Crystal::MethodBounds

@[MyBounds(x: 1..2)]
y = 1
p y
