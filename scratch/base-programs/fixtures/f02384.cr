def foo
  yield
end

a = 1

foo do
  if 1 == 1
    a = 'a'
    break
  end
  a = 1
end

a
