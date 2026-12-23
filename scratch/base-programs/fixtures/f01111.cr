def foo
  x = 1
  y = false || pointerof(x) || nil

  if !y
    return y
  end
  1
end

foo
