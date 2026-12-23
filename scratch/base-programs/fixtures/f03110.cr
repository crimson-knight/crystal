def foo
  yield
end

a = 1
f = foo do
  b = 2
  -> { a &+ b }
end
f.call
