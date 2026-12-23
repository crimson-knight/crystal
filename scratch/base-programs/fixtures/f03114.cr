def foo
  yield 1
  yield 2
  yield 3
end

a = 1
f = foo do |x|
  b = 1
  foo do |y|
    c = 1
    -> { a &+ b &+ c &+ x &+ y }
  end
end
f.call
