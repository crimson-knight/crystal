def bar
  yield
  a = 1
end

def foo
  bar { yield }
end

def z
  foo { return 2 }
end

z
