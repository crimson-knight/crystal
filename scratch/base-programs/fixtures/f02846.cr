def bar
  yield
end

def foo
  if 1 == 2
    bar do
      x = 1
    end
  else
    3
  end
end

foo
