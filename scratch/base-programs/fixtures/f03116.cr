def foo
  yield
end

def bar
  yield
end

a = 1
f = foo do
  b = 1
  bar do
    -> { a &+ b }
  end
end
f.call
