def raise(msg)
  while true
  end
end

fun foo(x : Int32) : Int32
  x &+ 5
end

fun bar : Int32 -> Int32
  return ->foo(Int32)
end

bar.call(3)
