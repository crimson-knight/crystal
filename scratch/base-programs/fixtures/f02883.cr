def foo(&)
  yield 1, 2, 4, 8, "", 32
end

foo do |_, *a, _, b|
   a[2] &+ b
end
