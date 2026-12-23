def foo(x, y)
  x &+ y
end

f = ->foo(Int32, Int32)
f.call(1, 2)
