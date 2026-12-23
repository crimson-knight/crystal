def foo(x : Nil, y, z)
  foo 1, y, z
  true
end

def foo(x, y, z)
  x + 2
  'a'
end

foo nil, z: 1, y: 2
