lib LibC
  fun exit : NoReturn
end

begin
  a = 2
  a = 'a'
  a = "hello"
rescue ex
  LibC.exit
end
a
