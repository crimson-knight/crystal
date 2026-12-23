def foo
  yield
end

def bar
  if 1 == 2
    l = 1
    foo {}
    l
  else
    2
  end
end

x = bar
