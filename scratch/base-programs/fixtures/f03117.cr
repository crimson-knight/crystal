def foo
  yield
end

def bar
  yield 3
end

a = 1
f = foo do
  b = 1
  bar do |x|
    x
    -> { a &+ b }
  end
end
f.call
