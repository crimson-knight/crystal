def foo
  x = uninitialized typeof(yield)
end

def bar
  foo { return }
end

bar
