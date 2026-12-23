def foo
  tup = {1, 'a'}
  yield *tup

  yield true, nil
end

foo do |x, y|
  {y, x}
end
