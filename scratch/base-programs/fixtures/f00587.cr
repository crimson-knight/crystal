def foo
  yield
end

foo do
  x = 1
  foo do
    x
  end
end
