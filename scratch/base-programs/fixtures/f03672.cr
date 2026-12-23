def foo(x = __END_LINE__)
  yield
  x
end

foo do
  1
end
