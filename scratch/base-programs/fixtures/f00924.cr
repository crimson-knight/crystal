@[Raises]
def foo
  1
end

def bar
  foo
end

def baz
  bar
end

foo
bar
baz
