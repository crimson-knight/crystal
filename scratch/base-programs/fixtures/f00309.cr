def foo
  yield 1, 'a', true, nil, 1.5, "hello"
end

foo do |x, *y, z, w|
  {x, y, z, w}
end
