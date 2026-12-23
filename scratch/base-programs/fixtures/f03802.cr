def foo
  x = 0
  x &+= yield 1
  x &+= yield 2
  x &+= yield 3
  x &+= yield 4
  x
end

foo do |i|
  if i == 1
    next 10
  elsif i == 2
    next 20
  elsif i == 3
    next 30
  end
  40
end
