class Public
end

private class Hidden < Public
end

@[Bounds(returns: :non_nil)]
def result : Public | Hidden
  Public.new
end
