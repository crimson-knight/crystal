def foo
  yield 1, 2, 3
end

foo do |*args|
  args[0] &+ args[1] &+ args[2]
end
