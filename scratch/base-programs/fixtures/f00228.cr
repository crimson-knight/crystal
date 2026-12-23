def foo
  yield 1
end

y = 'a'
foo do |x|
  y = x
end
y
