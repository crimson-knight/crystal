def foo(x : UInt8[_])
  'a'
end

x = uninitialized UInt8[2]
foo(x)
