def foo
  yield
end

foo do
  x = 1
  -> { x }
  1
end
