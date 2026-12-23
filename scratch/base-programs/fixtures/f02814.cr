def foo
  return 2
end

def bar
  yield
  foo
  1
end

bar {}
