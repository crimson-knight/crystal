def foo
  a = 1 || 2.0 || 'c'

  if !a.is_a?(Int32) && !a.is_a?(Float64)
    return true
  end

  a
end

foo
