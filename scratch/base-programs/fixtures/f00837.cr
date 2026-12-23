def foo(x, y)
  x
end

tup = {x: 1, y: 'a'}
foo **tup
