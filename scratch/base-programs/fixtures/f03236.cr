def foo(x)
  while x >= 0
    x = -0.5
  end
  x
end

foo(2).to_i!
