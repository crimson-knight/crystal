lib LibC
  fun exit : NoReturn
end

if 1 == 1
  a = 1
else
  a = 'a'
  LibC.exit
end

a
