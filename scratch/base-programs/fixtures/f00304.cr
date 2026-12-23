def foo
  yield 1
end

x = true
foo do |x|
  break
end
x
