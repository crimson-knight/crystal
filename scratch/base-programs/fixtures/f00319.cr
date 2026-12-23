def foo
  tup = {1, 'a'}
  yield tup, true
end

foo do |x, y, z|
end
