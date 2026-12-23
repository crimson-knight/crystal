class Alpha
end
private class Zed
end
def made
  flag = uninitialized Bool
  flag ? Alpha.new : Zed.new
end
@[Bounds(x: 1..2)]
def pick(x : Int32, y : typeof(made) = made)
end
