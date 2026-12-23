def foo
  yield
  a = 1.1
  a = 1
  a
end

foo {}.to_i!
