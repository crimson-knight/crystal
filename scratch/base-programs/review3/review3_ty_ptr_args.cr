def go(x : Array(Int32), y : Int32 | Nil)
  1
end
f = ->go(Array(Int32), Int32 | Nil)
p f.call([1], nil)
