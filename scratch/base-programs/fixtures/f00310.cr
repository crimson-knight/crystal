def foo
  yield 1
end

foo do |x, y, z, *w|
  {x, y, z, w}
end
