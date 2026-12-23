def foo(x)
  yield
  x = 1
end

foo(1) { 1 }
