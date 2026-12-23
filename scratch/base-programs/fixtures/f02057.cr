lib LibC
  fun exit : NoReturn
  struct S
    x : -> Int32
  end
end

s = LibC::S.new
s.x = ->{ LibC.exit }
s.x
