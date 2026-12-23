def foo(a : {{ type }})
  1
end

def foo(a : Int32.class)
  true
end

foo(Int32)
