def foo
  yield
end

def bar
  while true
    break 1
  end
  2
end

foo do
  bar
end
