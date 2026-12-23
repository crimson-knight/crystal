def foo
  a = 1
  yield a
  a
end

foo { |x| x = 2; x }
