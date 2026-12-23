lib LibC
  fun exit(Int32) : NoReturn
end

x = 'x'
while 1 == 2
  if true
    x = (LibC.exit(0); 1)
  end
end
x
10
