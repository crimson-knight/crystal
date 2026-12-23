def foo
  tup = {1, 'a'}
  yield *tup
end

foo do |x, y|
  {y, x}
end
