def foo
  yield({1, 'a'})
end

foo do |(x, y)|
  {x, y}
end
