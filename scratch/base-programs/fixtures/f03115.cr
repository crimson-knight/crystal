def foo
  yield
end

a = 1
f = foo do
  -> { a }
end
f.call
