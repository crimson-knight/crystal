private class Secret
end

@[Bounds(returns: :non_nil)]
def secrets : Array(Secret)
  [] of Secret
end
