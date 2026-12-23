def bar
  yield
  a = 2
end

def foo
  bar { 1 &+ yield }
end

foo { break 3 }
