def foo
  a = 1
  yield (a = 2)
  a
end

foo { }
