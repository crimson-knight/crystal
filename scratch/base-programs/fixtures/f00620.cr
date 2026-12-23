def capture(&block)
  block
end
while 1 == 1
  x = 1 == 2 ? 1 : nil
  if x
    capture do
      x &+ 1
    end
  end
end
