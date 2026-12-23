class Public
end

private class Hidden < Public
end

alias Result = Public | Hidden

@[Bounds(x: 1..2)]
def pick(x : Int32) : Result
  raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
  Public.new
end
