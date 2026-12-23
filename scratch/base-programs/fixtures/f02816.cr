def bar
  yield
  2
end

def foo
  if true
    bar { return 1 }
  else
    0
  end
end

foo
