lib LibC
  fun exit : NoReturn
end

a = ->(x : Int32) { 1 }
b = ->(x : Int32) { LibC.exit }
a || b
