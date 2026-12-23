def foo(x : UInt8[1])
  1
end

def foo(x : UInt8[2])
  'a'
end

x = uninitialized UInt8[2]
foo(x)
