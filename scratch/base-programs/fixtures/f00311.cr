def foo
  yield 1
  yield 1, 2
end

foo do |*args|
end
