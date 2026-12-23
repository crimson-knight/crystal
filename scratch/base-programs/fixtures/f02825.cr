def foo
  while true
    yield
  end
  1
end

foo do
  break 2
end
