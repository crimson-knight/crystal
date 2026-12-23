def foo
  yield
end

foo do
  a = nil || next 123
end
