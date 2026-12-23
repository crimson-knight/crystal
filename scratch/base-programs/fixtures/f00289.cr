def foo
  yield 1
end

z = 1
foo do |x|
  z = x
  x = "a"
end
z
