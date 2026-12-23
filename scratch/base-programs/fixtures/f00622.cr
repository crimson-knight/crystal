def capture(&block)
  block
end

def loop(&block)
  while 1 == 1
    block.call
  end
end

x = 1
loop do
  x = 1 == 2 ? 1 : nil
  if x
    capture do
      x &+ 1
    end
  end
end
