def foo(x : Int32 | String)
  'a'
end

def foo(x : ::Int32 | String)
  true
end

foo(1)
