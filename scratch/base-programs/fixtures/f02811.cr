def foo
  yield
end

def bar
  foo { return 1 }
  2
end

bar
