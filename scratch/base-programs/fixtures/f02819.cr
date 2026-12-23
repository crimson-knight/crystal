require "prelude"

def bar(y)
  yield y
end

def foo
  total = 0
  x = 1.5
  bar(x) { |z| total += z }
  x = 1
  bar(x) { |z| total += z }
  x = 1.5
  bar(x) { |z| total += z }
  total
end

foo.to_i
