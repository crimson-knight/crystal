def foo
  a = 0
  a &+= yield 1
  a &+= yield 2
  a
end

foo do |i|
  if i == 1
    next 10
  elsif i == 3
    break 20
  end
  30
end
