def raise(msg)
  while true
  end
end

fun add : Int32, Int32 -> Int32
  ->(x : Int32, y : Int32) { x &+ y }
end

add.call(3, 5)
