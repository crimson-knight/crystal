def capture(&block)
  block
end

x = "hello"
x = 1

capture do
  x &+ 1
end
