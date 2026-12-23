def foo(x : Int)
end

def bar(*args)
  foo *args
end

bar 'a', 1
