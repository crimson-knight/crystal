lib LibC
  fun exit : NoReturn
  fun foo(x : -> Int32) : Int32
end

LibC.foo ->{ LibC.exit }
