def capture(&block : -> Int32)
  block
end

lib LibC
  fun foo(x : ->)
end

a = 1
LibC.foo(capture do
  a
end)
