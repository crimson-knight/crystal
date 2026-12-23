def foo
  yield 1
  yield 'a'
end

foo do |x|
  x
end
