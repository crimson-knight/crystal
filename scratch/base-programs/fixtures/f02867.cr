def foo
  while 1 == 2
    yield
  end
  3
end

foo do
  break 10
end
