def foo
  a = 3
  f = -> { a }
  yield f.call
end

a = 1
f = foo do |x|
  -> { a &+ x }
end
f.call
