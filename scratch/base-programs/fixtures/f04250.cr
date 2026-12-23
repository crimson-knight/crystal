lib LibC
  fun exit(Int32) : NoReturn
end

x = 'x'
while 1 == 2
  x = LibC.exit(0).as(Int32)
end
x
10
