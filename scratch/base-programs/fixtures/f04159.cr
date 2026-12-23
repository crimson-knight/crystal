def foo(*binds)
  baz(binds)
end

def bar(**binds)
  baz(binds)
end

def baz(binds)
  binds
end

foo
bar
