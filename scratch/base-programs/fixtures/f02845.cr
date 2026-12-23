def foo
  yield

  return 1 if 1 == 2

  nil
end

x = foo { }
1
