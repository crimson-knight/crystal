def bar
  yield
  a = 1
end

def foo
  bar { yield }
end

foo { break 2 }
