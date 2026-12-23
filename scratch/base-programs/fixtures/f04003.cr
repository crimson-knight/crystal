def foo
  return 5, 3
end

v = foo
v[0] &- v[1]
