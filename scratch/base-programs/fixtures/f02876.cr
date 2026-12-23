def foo
  yield(1, (yield 3))
end

a = 0
foo do |x|
  a &+= x
end
a
