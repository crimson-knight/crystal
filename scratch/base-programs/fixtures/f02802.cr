def foo
  yield
end

x = 1
foo do
  x &+ 1
end
