def foo
  yield
end

a = 1
b = 1

foo do
  b = a
  if 1 == 1
    a = 'a'
    break
  end
  a = 1
end

b
