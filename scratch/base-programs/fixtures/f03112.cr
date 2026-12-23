def foo
  a = 1
  yield a
end

f = foo do |x|
  a = 2
  -> { a &+ x }
end
f.call
