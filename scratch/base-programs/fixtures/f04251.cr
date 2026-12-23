lib LibC
  fun exit(Int32) : NoReturn
end

x = 'x'
while 1 == 2
  if true
    x = if true
      LibC.exit(0)
    else
      3
    end
  end
end
x
10
