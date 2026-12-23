def foo
  return 1, *{3, 9}, 27
end

v = foo
v[3] &- v[2]
