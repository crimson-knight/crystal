def foo(x)
  while 1 == 2
    x = 1.5
    yield
  end
end

foo(1) do
end
