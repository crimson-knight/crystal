def foo
  yield
end

foo do
  next 1
end
