def foo
  yield
end

foo do
  include Int32
end
