def foo
  yield 1
end

x = true
foo do |x|
  next
end
x
