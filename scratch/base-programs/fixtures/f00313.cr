def foo
  tup = {1, 'a', true}
  yield tup
end

foo do |x, y|
  {x, y}
end
