def foo
  a = 0
  a &+= yield 4
  a &+= yield 5
  a
end

foo do |i|
  a = 0
  b = 0
  while a < 4
    a &+= 1
    next if a.unsafe_mod(2) == 0
    b &+= a
  end
  if b == i
    next 10
  end
  20
end
