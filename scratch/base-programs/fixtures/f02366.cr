lib LibC
  fun foo(x : Int32*)
end

a = 'a'
while 1 == 2
  LibC.foo(out x)
  a = x
end
a
