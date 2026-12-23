def foo(*args)
  foo args
end

def foo(args : Tuple)
  'a'
end

foo 1, 2, 3
