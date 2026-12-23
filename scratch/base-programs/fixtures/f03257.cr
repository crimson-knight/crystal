def foo(x, y)
  x &- y
end

tup = {x: 32, y: 10}
foo **tup
