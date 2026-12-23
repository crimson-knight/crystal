private class Secret
end

@[Bounds(returns: :non_nil)]
def table : Hash(String, Secret)
  {} of String => Secret
end
