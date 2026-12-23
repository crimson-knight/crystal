def bar(y)
  yield y
end

def foo
  x = 1.1
  x = 1
  bar(x) { |z| z }
end

foo.to_i!
