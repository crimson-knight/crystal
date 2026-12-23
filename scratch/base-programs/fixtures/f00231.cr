def foo
  yield
end

foo do |x|
  x
end
