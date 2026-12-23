def foo(x = 1)
  x &+ 1
end

foo(2) &+ foo
