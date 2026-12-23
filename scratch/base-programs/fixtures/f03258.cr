def foo(x, y)
  x &- y
end

tup = {y: 10, x: 32}
foo **tup
