def foo
  yield 1
  yield 2.5
end

total = 0
foo do |*args|
  total &+= args[0].to_i!
end
total
