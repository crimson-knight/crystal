def foo(x, *y, z = 10)
  {x, y, z}
end

foo 'a', true, 1.5
