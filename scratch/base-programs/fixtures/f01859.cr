def foo(x : Nil, y)
  foo 1, y
  true
end

def foo(x, y)
  x + 2
  'a'
end

foo nil, y: 2
