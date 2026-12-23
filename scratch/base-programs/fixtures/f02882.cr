def foo(&)
  yield 1, 2, 4, 8, 16, 32
end

foo do |_, a, *_, b|
  a &+ b
end
