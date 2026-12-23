def foo
  yield 1, 'a'
end

foo do |*args|
  args
end
