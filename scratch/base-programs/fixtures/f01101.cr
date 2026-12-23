def foo
  a = 1 || nil

  if false || (!a || false)
    return 1
  end

  a
end

foo
