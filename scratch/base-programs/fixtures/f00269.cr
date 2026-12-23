def foo
  yield
end

foo do
  extend Int32
end
