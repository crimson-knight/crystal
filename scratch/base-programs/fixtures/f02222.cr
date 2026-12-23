def foo(x : Int32 | String)
  'a'
end

def foo(x : String | Int32)
  true
end

foo(1)
