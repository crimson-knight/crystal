def foo(x : Int, y : Int, z : Int, w : Int)
end

def bar(*args)
  foo 'a', *args
end

bar 1, "a", 1.7
