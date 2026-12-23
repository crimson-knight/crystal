class Public
end

private class Hidden < Public
end

@[Bounds(x: 1..2)]
def pick(x : Int32, y : Public | Hidden = Public.new)
  x
end
