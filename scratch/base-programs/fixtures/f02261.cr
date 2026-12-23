def foo(x : Tuple())
  x
end

def bar(*args : *T) forall T
  args
end

foo(bar)
