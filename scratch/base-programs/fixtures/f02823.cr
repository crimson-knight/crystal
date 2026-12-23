def foo
  while true
    yield
    a = 3
  end
end

foo do
  break 1
end
