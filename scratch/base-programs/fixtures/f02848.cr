def foo
  yield
end

foo do
  while true
    break
  end
  1
end
