def foo
  yield
end

foo do
  CONST = 1
end
