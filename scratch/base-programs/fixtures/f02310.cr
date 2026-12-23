def foo(a : Bool, *b : Int32)
  1
end

def foo(*b : Int32)
  'a'
end

foo(true, 3, 4, 5)
