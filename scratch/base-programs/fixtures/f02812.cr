def foo
  yield
  return 1 if true
  return 2
end

def bar
  foo {}
end

bar
