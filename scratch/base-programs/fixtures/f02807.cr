def bar
  yield
end

def foo
  bar { yield }
end

a = foo { 1 }
