def foo(*args)
  bar 1, *args
end

def bar(name, *args)
  args
end

x = foo 2
x
