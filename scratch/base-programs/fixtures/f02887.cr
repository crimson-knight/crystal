def foo
  yield
  456
end

foo do
  a = nil || break 123
end
