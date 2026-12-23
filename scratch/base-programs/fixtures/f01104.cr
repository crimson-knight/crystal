def foo
  a = 1 || nil

  if (!a && !a) && !a
    return 1
  end

  a
end

foo
