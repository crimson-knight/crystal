def foo
  yield
end

x = typeof(nil && 1)
foo do
  if x
  end
end
x
