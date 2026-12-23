def foo
  yield 1
end

foo do |x|
  1
end
