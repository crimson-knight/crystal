def foo
  yield 1 if 1
  yield 2
end

f = foo do |x|
  -> { x }
end
f.call
