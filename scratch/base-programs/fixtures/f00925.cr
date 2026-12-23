@[Raises]
def foo
  -1
end

def foo1(first)
  foo2 if first
  foo4 if first
  foo
end

def foo2
  foo3
end

def foo3
  foo1(false)
end

def foo4
  foo2
end

foo1(true)
foo2
foo3
foo4
