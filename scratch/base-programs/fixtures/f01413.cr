def foo
  yield
end

foo do
  @foo = 1
end
