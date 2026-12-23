def foo
  if true && (y = 1 || nil)
  else
    return 1
  end
  y
end

foo
