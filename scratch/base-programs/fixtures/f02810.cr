def foo
  yield
  return 1
end

foo { }
2
