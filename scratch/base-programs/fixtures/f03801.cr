def foo
  yield 1
  yield 2
  yield 3
  yield 4
end

a = 0
foo do |i|
  next if i.unsafe_mod(2) == 0
  a &+= i
end
a
