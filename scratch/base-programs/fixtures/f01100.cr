def foo
  a = 1 || nil

  if (!a && false) || false
    return 1
  end

  a
end

foo
