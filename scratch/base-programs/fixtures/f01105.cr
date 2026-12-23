def foo
  a = 1 || 2.0 || 'c' || ""

  if a.is_a?(Float64) || a.is_a?(Char) || a.is_a?(String)
    return 1
  end

  a
end

foo
