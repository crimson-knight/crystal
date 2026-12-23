def foo
  yield 1
  yield 2
  yield 3
end

a = 0
foo do |x|
  a &+= x
  next if 1 == 1
  break
end
a
