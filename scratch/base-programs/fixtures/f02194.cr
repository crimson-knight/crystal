def foo(a : Int32.class)
  true
end

def foo(a : {{ type }})
  1
end

foo(Int32)
