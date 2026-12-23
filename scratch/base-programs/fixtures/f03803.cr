def foo
  yield 1
end

foo do |i|
  if i == 1
    break 20
  else
    next 10
  end
end
