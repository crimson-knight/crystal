def foo(x, y)
  x
end

tup = {y: 'a', x: 1}
foo **tup
