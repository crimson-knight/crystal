lib LibC
  fun exit(Int32) : NoReturn
end

x = 'x'
while 1 == 2
  if true
    x = (LibC.exit(0); 1)
  end
  y = x
  z = y
  x = z
end
x
10
