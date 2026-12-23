def foo
  yield
end

f = foo do
  x = 1
  -> { x }
end

f.call
