def foo
  yield
  yield
end

a = 0
foo { a &+= 1; break }
a
