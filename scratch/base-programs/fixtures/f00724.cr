def foo(x : String.class)
  1
end

def foo(x : ::String.class)
  'a'
end

foo(String)
