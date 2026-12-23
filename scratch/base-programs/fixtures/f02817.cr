def bar
  if true
    yield
  end
end

def foo
  bar { return 1 }
  2
end

foo
