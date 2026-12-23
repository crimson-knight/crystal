def foo
  if true
    yield
  end

  1
end

foo do
  1
end
