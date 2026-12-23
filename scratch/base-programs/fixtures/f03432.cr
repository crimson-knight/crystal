def foo
  if false
    1 || 1.1
  else
    return 1
  end
  return 0
end

foo
